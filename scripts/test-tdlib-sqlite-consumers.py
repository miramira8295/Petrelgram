"""Emit a host test of the checked TDLib SQLite read branches and webpage save callback."""
from pathlib import Path
import re
import sys

src = Path(sys.argv[1]) / 'td/telegram'
print('''
#include "td/db/SqliteKeyValueAsync.h"
#include "td/utils/check.h"
#include "td/utils/logging.h"
using namespace td;
''')

def method(file, name):
    text = (src / (file + '.cpp')).read_text()
    begin = text.index('void ' + file + '::' + name + '(')
    return text[begin:text.index('\n}', begin) + 2]

cases = []
for manager, name, row, waiters in [
        ('UserManager', 'user', 'user_id', 'load_user_from_database_queries_'),
        ('UserManager', 'secret_chat', 'secret_chat_id', 'load_secret_chat_from_database_queries_'),
        ('ChatManager', 'chat', 'chat_id', 'load_chat_from_database_queries_'),
        ('ChatManager', 'channel', 'channel_id', 'load_channel_from_database_queries_'),
        ('CommunityManager', 'community', 'community_id', 'load_community_from_database_queries_'),
        ('WebPagesManager', 'web_page', 'web_page_id', 'load_web_page_from_database_queries_'),
        ('WebPagesManager', 'web_page_instant_view', 'web_page_id', 'load_local_web_page_instant_view_queries_'),
        ('UserManager', 'contacts', None, 'load_contacts_queries_'),
        ('UserManager', 'imported_contacts', None, 'load_imported_contacts_queries_'),
        ('MessagesManager', 'active_live_location_message_full_ids', None, 'load_active_live_location_messages_queries_')]:
    handler = method(manager, 'on_load_' + name + '_from_database')
    start = handler.index('  if (r_value.is_error())')
    end = handler.index('  auto value = r_value.move_as_ok();') + len('  auto value = r_value.move_as_ok();')
    # The stored data, loaded flag, writes, and binlog may only be touched below the error branch.
    assert re.search(r'\.insert\(|save_\w+\(|binlog_erase\(|loaded_ = true', handler[:start]) is None
    checked = handler[start:end]
    waiter_type = 'FlatHashMap<int, vector<Promise<Unit>>>' if row else 'vector<Promise<Unit>>'
    wait = f'{waiters}[1]' if row else waiters
    args = 'int ' + row + ', ' if row else ''
    args += 'Result<string> r_value'
    force = 'if (!force)' in checked
    if force:
        args += ', bool force = false'
    args_at_call = '1, ' if row else ''
    cases.append(name)
    print(f'''
static void test_{name}() {{
  {waiter_type} {waiters};
  bool loaded = false;
  string applied;
  int errors = 0, successes = 0;
  auto load = [&]({args}) {{
{checked}
    loaded = true;
    applied = std::move(value);
    set_promises({wait});
  }};
  auto observe = [&](bool ok) {{
    {wait}.push_back(PromiseCreator::lambda([&, ok](Result<> r) {{
      CHECK(r.is_ok() == ok);
      if (ok) {{ ++successes; }} else {{ CHECK(r.error().code() == 10); ++errors; }}
    }}));
  }};
  observe(false);
  observe(false);
''')
    if force:
        print(f'  load({args_at_call}Status::Error(10, "temporary"), true); CHECK(!loaded && !{waiters}.empty());')
    print(f'''  load({args_at_call}Status::Error(10, "temporary"));
  CHECK(!loaded && {waiters}.empty() && errors == 2);
  observe(true);
  load({args_at_call}string("durable value"));
  CHECK(loaded && applied == "durable value" && successes == 1);
}}
''')

for manager, entity in [('UserManager','user'), ('ChatManager','chat'), ('ChatManager','channel'),
                        ('CommunityManager','community')]:
    text = (src / (manager + '.cpp')).read_text()
    key = entity + '_id'
    query = 'try_get(get_' + entity + '_full_database_key(' + key + '))'
    start = text.index('  if (stored.is_error())',text.index(query))
    end = text.index('\n  }', start) + len('\n  }')
    branch = text[start:end]
    flag = 'unavailable_' + entity + '_fulls_'
    cases.append(entity + '_full')
    print(f'''static void test_{entity}_full() {{
  int {key} = 1;
  FlatHashMap<int, int> {flag};
  auto load = [&](Result<string> stored) -> const int* {{
    {flag}[{key}] = 1;
{branch}
    return &{key};
  }};
  CHECK(load(Status::Error(10, "temporary")) == nullptr && {flag}.empty());
  CHECK(load(string("valid")) != nullptr);
}}
''')

save = method('WebPagesManager', 'save_web_page')
start = save.index('  const auto generation = ++last_save_generation_;')
end = save.index('  LOG(', start)
stamp = save[start:end]
assert 'web_page_id, generation, result.is_ok()' in save
one = method('WebPagesManager', 'on_save_web_page_to_database')
body = one[one.index('{'):]
print('''
struct WebPageFixture {
  uint64 save_generation_ = 0;
  mutable uint64 log_event_id_ = 0;
};
struct WebSaveFixture {
  uint64 last_save_generation_ = 0;
  WebPageFixture page;
  bool present = true;
  uint64 erased = 0;
  using WebPage = WebPageFixture;
  using WebPageId = int;
  WebSaveFixture *G() { return this; }
  bool close_flag() const { return false; }
  WebSaveFixture *td_db() { return this; }
  WebSaveFixture *get_binlog(int = 0, const char * = "", int = 0) { return this; }
  const WebPage *get_web_page(int) { return present ? &page : nullptr; }
  void binlog_erase(WebSaveFixture *, uint64 id) { erased = id; }
  uint64 start() { auto *web_page = &page;
''' + stamp + '''
    return generation;
  }
  void finish(int web_page_id, uint64 generation, bool success)
''' + body + '''
};
void test_sqlite_consumers() {
''')
for name in cases:
    print(f'  test_{name}();')
print('''
  WebSaveFixture saves;
  saves.page.log_event_id_ = 12;
  auto first = saves.start(), second = saves.start();
  saves.finish(1, first, true);
  saves.finish(1, second, false);
  CHECK(saves.erased == 0 && saves.page.log_event_id_ == 12);
  saves.present = false;
  saves.finish(1, second, true);
  saves.page = {};
  saves.present = true;
  saves.page.log_event_id_ = 34;
  auto replacement = saves.start();
  saves.finish(1, second, true);
  CHECK(saves.erased == 0 && saves.page.log_event_id_ == 34);
  saves.finish(1, replacement, true);
  CHECK(saves.erased == 34 && saves.page.log_event_id_ == 0);
}
''')
