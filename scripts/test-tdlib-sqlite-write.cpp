// Run with the patched TDLib tddb, tdsqlite, tdactor and tdutils host targets.
// The caller supplies an empty temporary directory. No application databases are used.
#include "td/actor/ConcurrentScheduler.h"
#include "td/db/SqliteKeyValueAsync.h"
#include "td/utils/check.h"

#include <cstdio>
#include <filesystem>
#include <vector>

using namespace td;

void test_sqlite_consumers();

int main(int argc, char **argv) {
  test_sqlite_consumers();
  std::puts("PASS: persistent entity reads, contact lists, live locations, full profiles and web page save ownership");
  CHECK(argc == 2 && std::filesystem::is_empty(argv[1]));
  string path = (std::filesystem::path(argv[1]) / "kv.sqlite").string();
  ConcurrentScheduler scheduler(0);
  scheduler.start();
  auto db = SqliteDb::open_with_key(path, true, DbKey::empty()).move_as_ok();
  auto other = SqliteDb::open_with_key(path, false, DbKey::empty()).move_as_ok();
  std::shared_ptr<SqliteConnectionSafe> conn;
  std::shared_ptr<SqliteKeyValueSafe> safe;
  unique_ptr<SqliteKeyValueAsyncInterface> writer;
  {
    auto guard = scheduler.get_main_guard();
    conn = std::make_shared<SqliteConnectionSafe>();
    safe = std::make_shared<SqliteKeyValueSafe>("kv", conn);
    conn->set(db.clone());
    safe->get();  // initialize statements before testing storage failures
    writer = create_sqlite_key_value_async(safe, 0);
  }
  db.exec("PRAGMA busy_timeout=0").ensure();
  std::vector<int> completions;
  auto result = [&](bool expect_ok, int error_code = -1) {
    return PromiseCreator::lambda([&, expect_ok, error_code](Result<> r) {
      CHECK(r.is_ok() == expect_ok);
      CHECK(error_code == -1 || r.error().code() == error_code);
      completions.push_back(r.is_ok() ? 0 : r.error().code());
    });
  };
  auto run_for = [&](double seconds) {
    auto until = Time::now() + seconds;
    while (Time::now() < until) {
      scheduler.run_main(0.005);
    }
  };
  auto await = [&](size_t n) {
    auto until = Time::now() + 3;
    while (completions.size() < n && Time::now() < until) {
      scheduler.run_main(0.01);
    }
    CHECK(completions.size() == n);
    completions.clear();
  };
  auto stored = [&](Slice key) {
    auto guard = scheduler.get_main_guard();
    return safe->get().get(key);
  };

  {
    auto guard = scheduler.get_main_guard();
    writer->set("stable", "old", result(true));
    writer->set("removed", "old", result(true));
  }
  await(2);
  other.exec("BEGIN IMMEDIATE").ensure();
  CHECK(db.begin_write_transaction().is_error());
  CHECK(db.commit_transaction().is_error());
  {
    auto guard = scheduler.get_main_guard();
    writer->set("stable", "intermediate", result(true));
    writer->set("stable", "new", result(true));
    writer->erase("removed", result(true));
  }
  run_for(0.06);
  CHECK(completions.empty() && stored("stable") == "old" && stored("removed") == "old");
  other.exec("ROLLBACK").ensure();
  await(3);
  CHECK(stored("stable") == "new" && stored("removed").empty());

  // Force a statement error on the second insert. Neither key may survive.
  db.exec("CREATE TRIGGER reject_second BEFORE INSERT ON kv WHEN (SELECT count(*) FROM kv) >= 2 "
          "BEGIN SELECT RAISE(ABORT, 'test constraint'); END").ensure();
  {
    auto guard = scheduler.get_main_guard();
    FlatHashMap<string, string> all;
    all["a"] = "value";
    all["b"] = "value";
    writer->set_all(std::move(all), result(false, 19));  // SQLITE_CONSTRAINT
  }
  await(1);
  CHECK(stored("a").empty() && stored("b").empty() && stored("stable") == "new");
  db.exec("DROP TRIGGER reject_second").ensure();

  db.exec("PRAGMA query_only=ON").ensure();
  {
    auto guard = scheduler.get_main_guard();
    writer->set("stable", "wrong", result(false, 8));  // SQLITE_READONLY
    writer->erase_by_prefix("st", result(false, 8));  // must observe the failed barrier
  }
  await(2);
  CHECK(stored("stable") == "new");
  db.exec("PRAGMA query_only=OFF").ensure();

  db.exec("ALTER TABLE kv RENAME TO temporarily_unavailable").ensure();
  {
    auto guard = scheduler.get_main_guard();
    writer->get("stable", PromiseCreator::lambda([&](Result<string> r) {
      CHECK(r.is_error() && r.error().code() == 1);  // error, not an empty result or database deletion
      completions.push_back(r.error().code());
    }));
  }
  await(1);
  db.exec("ALTER TABLE temporarily_unavailable RENAME TO kv").ensure();
  {
    auto guard = scheduler.get_main_guard();
    writer->get("stable", PromiseCreator::lambda([&](Result<string> r) {
      CHECK(r.is_ok() && r.ok() == "new");
      completions.push_back(0);
    }));
  }
  await(1);

  // An active transaction belongs to another synchronous user of this connection.
  db.begin_write_transaction().ensure();
  db.begin_read_transaction().ensure();
  {
    auto guard = scheduler.get_main_guard();
    safe->get().set("owner", "kept");
    writer->erase_by_prefix("own", result(false, 5));  // SQLITE_BUSY
  }
  await(1);
  db.commit_transaction().ensure();
  db.commit_transaction().ensure();
  CHECK(stored("owner") == "kept");

  // With a rollback journal, a reader lets BEGIN IMMEDIATE and the update
  // succeed but prevents COMMIT. The writer must roll that batch back.
  db.exec("PRAGMA journal_mode=DELETE").ensure();
  other.exec("BEGIN").ensure();
  other.exec("SELECT count(*) FROM kv").ensure();
  {
    auto guard = scheduler.get_main_guard();
    writer->erase_by_prefix("own", result(false, 5));  // SQLITE_BUSY
  }
  await(1);
  CHECK(stored("owner") == "kept");
  db.begin_write_transaction().ensure();
  db.exec("UPDATE kv SET v=v").ensure();
  CHECK(db.commit_transaction().is_error());  // cannot commit with the external reader
  other.exec("COMMIT").ensure();
  db.commit_transaction().ensure();  // same outer transaction is still active
  {

    auto guard = scheduler.get_main_guard();
    writer->erase_by_prefix("own", result(true));
  }
  await(1);
  CHECK(stored("owner").empty());

  // After the deferred retry a persistent lock completes the accepted batch once.
  other.exec("BEGIN IMMEDIATE").ensure();
  {
    auto guard = scheduler.get_main_guard();
    writer->set("retry", "uncommitted", result(false, 5));
  }
  await(1);
  run_for(0.3);
  CHECK(completions.empty() && stored("retry").empty());
  other.exec("ROLLBACK").ensure();

  // A forced close reports a still-pending batch failure and never hangs.
  other.exec("BEGIN IMMEDIATE").ensure();
  {
    auto guard = scheduler.get_main_guard();
    writer->set("busy", "uncommitted", Promise<Unit>());
    writer->set("pending", "uncommitted", result(false));
  }
  run_for(0.05);
  CHECK(completions.empty());
  {
    auto guard = scheduler.get_main_guard();
    writer->close(result(false));
  }
  await(2);
  other.exec("ROLLBACK").ensure();
  CHECK(stored("busy").empty() && stored("pending").empty());
  {
    auto guard = scheduler.get_main_guard();
    writer.reset();
    writer = create_sqlite_key_value_async(safe, 0);
    writer->set("after", "restart", result(true));
    writer->close(result(true));
  }
  await(2);
  {
    auto guard = scheduler.get_main_guard();
    writer.reset();
    writer = create_sqlite_key_value_async(safe, 0);
    db.exec("PRAGMA query_only=ON").ensure();
    writer->set("fire", "uncommitted", Promise<Unit>());
  }
  run_for(0.1);
  CHECK(completions.empty());
  db.exec("PRAGMA query_only=OFF").ensure();
  {
    auto guard = scheduler.get_main_guard();
    writer->close(result(false, 8));  // only the failed fire-and-forget write set the close error
  }
  await(1);
  CHECK(stored("fire").empty());
  CHECK(stored("after") == "restart" && stored("stable") == "new");
  {
    auto guard = scheduler.get_main_guard();
    writer.reset();
    safe->close();
    conn->close();
  }
  scheduler.finish();
  std::puts("PASS: TDLib KV actor lock retry, atomic writes, read-only barriers, nested transactions, failed COMMIT, close and recovery");
}
