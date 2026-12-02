// Built by test-tdlib-notification-group.py with the same pinned TDLib as the app.
// Use the production synchronous dialog database and notification-group methods with
// in-process dialog/actor fixtures. The SQLite file lives in a fresh temporary directory.
#include "td/utils/algorithm.h"

#include "td/telegram/DialogDb.cpp"
#include "td/db/DbKey.h"
#include "td/utils/FlatHashSet.h"
#include "td/telegram/NotificationGroupInfo.h"

#include <cstdio>
#include <tuple>
#include <functional>
#include <map>
#include <filesystem>
#include <algorithm>
namespace td {
int VERBOSITY_NAME(notifications) = VERBOSITY_NAME(INFO);
}
using namespace td;
namespace fixture {
class MessagesManager;
class NotificationManager;
struct TestAuth {
  bool is_bot() const { return false; }
};
struct Users {
  int get_secret_chat_date(SecretChatId) { return 1; }
};
struct Runtime {
  MessagesManager* messages_manager_;
  NotificationManager* notification_manager_;
  TestAuth* auth_manager_;
  Users* user_manager_;
};
enum class NotificationGroupType { Messages, Mentions, SecretChat, Calls };
using PendingLoad = std::tuple<NotificationGroupId, DialogId, NotificationGroupType>;
std::vector<PendingLoad> pending_loads;
NotificationManager* running_notification_manager;
struct NotificationActor {
  NotificationManager* get_actor_unsafe() const { return running_notification_manager; }
};
std::vector<std::function<void()>> actions;
struct Event {
  template<class F>
  static auto from_lambda(F fn) { return fn; }
};
template<class F>
void send_event_later(NotificationActor, F fn) { actions.emplace_back(std::move(fn)); }
void send_closure_later(NotificationActor, bool (NotificationManager::*)(NotificationGroupId, DialogId, NotificationGroupType),
                        NotificationGroupId id, DialogId dialog, NotificationGroupType type) {
  pending_loads.emplace_back(id, dialog, type);
}
struct Index {
  NotificationActor notification_manager() { return {}; }
  DialogDbSyncInterface* db;
  DialogDbSyncInterface* get_dialog_db_sync() { return db; }
  Index* td_db() { return this; }
  Index* get_binlog_pmc() { return this; }
  bool use_message_database() { return true; }
  bool close_flag() { return false; }
  void set(Slice, std::string value) { saved = std::move(value); }
  std::string saved;
};
Index global{};
Index* G() { return &global; }
struct Notification {
  NotificationId notification_id;
  int date;
  Notification(NotificationId id, int date, bool = false, int = 0) : notification_id(id), date(date) {}
};
int create_new_secret_chat_notification() { return 0; }
struct NotificationGroupFromDatabase {
  DialogId dialog_id;
  int total_count = 0;
  NotificationGroupType type{};
  vector<Notification> notifications;
};
struct Info {
  NotificationGroupInfo message_notification_group_, mention_notification_group_;
  int pinned_message_notification_message_id_ = 0;
  NotificationId new_secret_chat_notification_id_;
  vector<int> pending_new_mention_notifications_, pending_new_message_notifications_;
  vector<Notification> mentions, messages;
};
class MessagesManager {
 public:
  struct Dialog {
    DialogId dialog_id;
    Info* notification_info{};
    int unread_mention_count = 0, unread_reaction_count = 0, unread_poll_vote_count = 0;
    int server_unread_count = 0, local_unread_count = 0;
  };
  std::map<int64, Dialog> dialogs;
  FlatHashMap<NotificationGroupId, DialogId, NotificationGroupIdHash> notification_group_id_to_dialog_id_;
  FlatHashSet<DialogId, DialogIdHash> failed_to_load_dialogs_;
  bool have_stale_notification_group_index_ = false;
  Runtime* td_;
  std::vector<DialogId> saves;
  bool running_get_channel_difference(DialogId id) const { return false; }
  FlatHashSet<DialogId, DialogIdHash> get_channel_difference_to_log_event_id_;
  NotificationGroupId get_dialog_notification_group_id(Dialog*, NotificationGroupType);
  bool split_shared_notification_group(Dialog*);
  bool is_cached_message_group_owner(NotificationGroupId, DialogId, bool);
  void on_dialog_updated(DialogId id, const char*) { saves.push_back(id); }
  Dialog* get_dialog(DialogId id) {
    auto it = dialogs.find(id.get());
    return it == dialogs.end() ? nullptr : &it->second;
  }
  Dialog* get_dialog_force(DialogId id, const char*) {
    CHECK(id.is_valid());
    auto* d = get_dialog(id);
    if (!d) failed_to_load_dialogs_.insert(id);
    return d;
  }
  bool is_dialog_notification_group_id(Dialog* d, NotificationGroupId id) {
    return d && d->notification_info && id.is_valid() &&
           (d->notification_info->message_notification_group_.has_group_id(id) ||
            d->notification_info->mention_notification_group_.has_group_id(id));
  }
  NotificationGroupInfo& get_notification_group_info(Dialog* d, bool m) {
    return m ? d->notification_info->mention_notification_group_
             : d->notification_info->message_notification_group_;
  }
  int get_dialog_pending_notification_count(Dialog* d, bool mention) {
    return mention ? d->unread_mention_count : d->server_unread_count + d->local_unread_count;
  }
  vector<Notification> get_message_notifications_from_database_force(Dialog* d, bool mention, int) {
    return mention ? d->notification_info->mentions : d->notification_info->messages;
  }
  void set_dialog_last_notification(DialogId, NotificationGroupInfo& info, int date, NotificationId id,
                                    const char* source) {
    info.set_last_notification(date, id, source);
  }
  NotificationGroupFromDatabase get_message_notification_group_force(NotificationGroupId);
  Result<bool> is_message_notification_group_id_reserved(NotificationGroupId);
  Dialog* get_cached_notification_group_dialog(NotificationGroupId);
  Dialog* get_indexed_notification_group_dialog(const NotificationGroupKey&);
  void restore_notification_group_index(Dialog*, NotificationGroupInfo&);
  vector<NotificationGroupKey> get_message_notification_group_keys_from_database(NotificationGroupKey&, int32);
};

class NotificationManager {
 public:
  bool is_disabled() { return false; }
  size_t get_max_notification_group_size() const { return 10; }
  NotificationGroupId current_notification_group_id_;
  std::vector<NotificationGroupId> call_notification_group_ids_;
  struct Group {
    NotificationGroupType type{};
    vector<Notification> notifications;
    vector<int> pending_notifications;
    int total_count{};
    bool is_being_loaded_from_database{};
  };
  std::map<NotificationGroupKey, Group> groups_;
  struct Timers {
    FlatHashSet<int64> entries;
    bool has_timeout(int64 id) { return entries.count(id) != 0; }
    void cancel_timeout(int64 id, const char* = nullptr) { entries.erase(id); }
  };
  Timers flush_pending_notifications_timeout_, flush_pending_updates_timeout_;
  FlatHashSet<int32> running_get_chat_difference_, pending_updates_;
  void delete_group(std::map<NotificationGroupKey, Group>::iterator it) { groups_.erase(it); }
  std::vector<int> delivered_counts;
  void record_count(NotificationGroupId, int count) { delivered_counts.push_back(count); }
  bool can_apply_message_group_update(NotificationGroupId, DialogId, bool);
  void try_reuse_notification_group_id(NotificationGroupId, DialogId);
  int max_notification_group_count_ = 5;
  void before_get_chat_difference(NotificationGroupId) {}
  auto get_group(NotificationGroupId id) {
    return std::find_if(groups_.begin(), groups_.end(),
                        [&](const auto& it) { return it.first.group_id == id; });
  }
  auto get_group_force(NotificationGroupId id) {
    auto it = get_group(id);
    if (it == groups_.end() && !td::contains(call_notification_group_ids_, id)) {
      auto result = td_->messages_manager_->get_message_notification_group_force(id);
      if (result.dialog_id.is_valid()) {
        it = groups_.emplace(NotificationGroupKey{id, result.dialog_id, 0},
                             Group{result.type, std::move(result.notifications), {}}).first;
      }
    }
    return it;
  }
  bool load_group_force(NotificationGroupId, DialogId, NotificationGroupType);
  bool can_use_notification_group(NotificationGroupId, DialogId, NotificationGroupType);
  Runtime* td_;
  NotificationGroupId get_next_notification_group_id();
};
#include "notification-group-methods.inc"
void run(const char* path) {
  CHECK(std::filesystem::is_empty(path));
  auto db = SqliteDb::open_with_key((std::filesystem::path(path) / "notifications.sqlite").string(), true,
                                    DbKey::empty())
                .move_as_ok();
  db.exec("CREATE TABLE dialogs (dialog_id INT8 PRIMARY KEY, dialog_order INT8, data BLOB, folder_id INT4)")
      .ensure();
  db.exec(
        "CREATE TABLE notification_groups (notification_group_id INT4 PRIMARY KEY, dialog_id INT8, "
        "last_notification_date INT4)")
      .ensure();
  db.exec(
        "CREATE INDEX notification_group_by_last_notification_date ON notification_groups "
        "(last_notification_date,dialog_id,notification_group_id) WHERE last_notification_date IS NOT NULL")
      .ensure();
  auto writes = db.clone();
  DialogDbImpl idx(std::move(db));
  global.db = &idx;
  MessagesManager m;
  NotificationManager nm;
  TestAuth auth;
  Users users;
  Runtime rt{&m, &nm, &auth, &users};
  m.td_ = &rt;
  nm.td_ = &rt;
  running_notification_manager = &nm;
  auto id = [](int n) { return NotificationGroupId(n); };
  auto dialog = [](int n) { return DialogId(static_cast<int64>(n)); };
  auto key = [&](int gid, int chat, int date) { return NotificationGroupKey(id(gid), dialog(chat), date); };
  auto write = [&](int chat, vector<NotificationGroupKey> keys) {
    idx.add_dialog(dialog(chat), FolderId(), 0, BufferSlice("data"), std::move(keys));
  };
  Info right{NotificationGroupInfo(id(10)), NotificationGroupInfo(id(11))}, wrong{},
      other{NotificationGroupInfo(id(8)), NotificationGroupInfo(id(9))};
  m.dialogs.emplace(1, MessagesManager::Dialog{dialog(1), &right});
  m.dialogs.emplace(2, MessagesManager::Dialog{dialog(2), &wrong});
  m.dialogs.emplace(3, MessagesManager::Dialog{dialog(3), &other});
  write(2, {key(5, 2, 100), key(6, 2, 99), key(7, 2, 98)});
  write(3, {key(8, 3, 90), key(9, 3, 90)});
  write(1, {key(10, 1, 80), key(11, 1, 80)});
  vector<NotificationGroupKey> initial_keys;
  right.message_notification_group_.add_group_key_if_changed(initial_keys, dialog(1));
  right.mention_notification_group_.add_group_key_if_changed(initial_keys, dialog(1));
  CHECK(initial_keys.size() == 2);
  CHECK(!m.get_message_notification_group_force(id(5)).dialog_id.is_valid());
  // A reservation check must not materialize a phantom group, even for a dialog with no group.
  nm.current_notification_group_id_ = id(4);
  nm.call_notification_group_ids_.push_back(id(12));
  nm.groups_.emplace(key(13, 2, 70), NotificationManager::Group{});
  m.notification_group_id_to_dialog_id_.emplace(id(14), dialog(2));
  CHECK(nm.get_next_notification_group_id() == id(15) && global.saved == "15");
  // Refill from raw tuples after three unowned rows, including equal timestamp + chat ties.
  NotificationGroupKey cursor;
  cursor.last_notification_date = INT_MAX;
  auto first = m.get_message_notification_group_keys_from_database(cursor, 2);
  CHECK(first.size() == 2 && first[0].group_id == id(9) && first[1].group_id == id(8));
  auto second = m.get_message_notification_group_keys_from_database(cursor, 2);
  CHECK(second.size() == 2 && second[0].group_id == id(11) && second[1].group_id == id(10));
  CHECK(m.get_message_notification_group_keys_from_database(cursor, 2).empty() &&
        cursor.last_notification_date == 0);
  CHECK(idx.get_notification_group(id(5)).ok().dialog_id == dialog(2));
  // An existing group's metadata remains available when the persisted index points somewhere else.
  write(2, {key(10, 2, 80)});
  CHECK(m.get_indexed_notification_group_dialog(key(10, 2, 80))->dialog_id == dialog(1));
  CHECK((m.saves == std::vector<DialogId>{dialog(1)}));
  // Exercise the actual key-preserving resave and a late recycle belonging to a different dialog.
  vector<NotificationGroupKey> pending;
  right.message_notification_group_.add_group_key_if_changed(pending, dialog(1));
  write(1, std::move(pending));
  write(2, {key(10, 0, 0)});
  CHECK(idx.get_notification_group(id(10)).ok().dialog_id == dialog(1));
  write(1, {key(10, 0, 0)});
  CHECK(idx.get_notification_group(id(10)).is_error());
  right.mentions = {{NotificationId(34), 41}, {NotificationId(20), 29}};
  right.pending_new_mention_notifications_.push_back(1);
  m.get_dialog(dialog(1))->unread_mention_count = 3;
  auto mention_group = m.get_message_notification_group_force(id(11));
  CHECK(mention_group.dialog_id == dialog(1) && mention_group.type == NotificationGroupType::Mentions);
  CHECK(mention_group.total_count == 2 && mention_group.notifications.size() == 2);
  CHECK(mention_group.notifications[0].notification_id == NotificationId(20));
  CHECK(mention_group.notifications[1].notification_id == NotificationId(34));
  // A stale cache entry must not suppress a valid database owner on reload.
  m.notification_group_id_to_dialog_id_[id(11)] = dialog(2);
  CHECK(m.get_cached_notification_group_dialog(id(11)) == nullptr);
  CHECK(m.get_indexed_notification_group_dialog(key(11, 1, 80))->dialog_id == dialog(1));
  // An invalid raw owner never reaches the validated dialog accessor.
  CHECK(m.get_indexed_notification_group_dialog(key(16, 0, 80)) == nullptr);
  // Separate two real owners without losing message/mention removal and delivery watermarks.
  Info duplicate{NotificationGroupInfo(id(11)), {}};
  m.dialogs.emplace(4, MessagesManager::Dialog{dialog(4), &duplicate});
  duplicate.message_notification_group_.set_last_notification(80, NotificationId(50), "fixture");
  duplicate.message_notification_group_.set_max_removed_notification_id(NotificationId(22),
                                                                        NotificationObjectId(), "fixture");
  duplicate.messages = {{NotificationId(50), 80}};
  m.get_dialog(dialog(4))->server_unread_count = 1;
  auto messages_type = NotificationGroupType::Messages;
  auto mentions_type = NotificationGroupType::Mentions;
  auto calls_type = NotificationGroupType::Calls;
  CHECK(m.get_dialog_notification_group_id(m.get_dialog(dialog(4)), messages_type) == id(16));
  CHECK(right.mention_notification_group_.get_group_id() == id(11));
  CHECK(duplicate.message_notification_group_.get_last_notification_id() == NotificationId(50));
  CHECK(duplicate.message_notification_group_.is_removed_notification_id(NotificationId(22)));
  CHECK(!nm.load_group_force(id(16), dialog(1), messages_type));
  CHECK(!nm.load_group_force(id(99), dialog(1), messages_type));
  // On cold restore, keep the historical mentions projection and rehydrate messages on a later actor turn.
  Info shared{NotificationGroupInfo(id(30)), NotificationGroupInfo(id(30))};
  m.dialogs.emplace(5, MessagesManager::Dialog{dialog(5), &shared});
  auto both = m.get_dialog(dialog(5));
  both->server_unread_count = 2;
  both->unread_mention_count = 1;
  shared.messages = {{NotificationId(70), 90}, {NotificationId(65), 87}};
  shared.mentions = {{NotificationId(72), 91}};
  shared.message_notification_group_.set_max_removed_notification_id(NotificationId(50), {}, "fixture");
  shared.mention_notification_group_.set_max_removed_notification_id(NotificationId(60), {}, "fixture");
  write(5, {key(30, 5, 91)});
  auto cold = m.get_message_notification_group_force(id(30));
  CHECK(cold.type == mentions_type && cold.dialog_id == dialog(5) && cold.total_count == 1 &&
        cold.notifications[0].notification_id == NotificationId(72));
  auto moved = shared.message_notification_group_.get_group_id();
  CHECK(moved != id(30) && moved.is_valid() && shared.mention_notification_group_.get_group_id() == id(30));
  CHECK((pending_loads == std::vector<PendingLoad>{{moved, dialog(5), messages_type}}));
  CHECK(nm.load_group_force(moved, dialog(5), messages_type));
  auto restored = m.get_message_notification_group_force(moved);
  CHECK(restored.total_count == 2 && restored.notifications.size() == 2);
  CHECK(restored.notifications[0].notification_id == NotificationId(65));
  CHECK(restored.notifications[1].notification_id == NotificationId(70));
  CHECK(shared.message_notification_group_.is_removed_notification_id(NotificationId(50)));
  CHECK(!shared.message_notification_group_.is_removed_notification_id(NotificationId(60)));
  CHECK(shared.mention_notification_group_.is_removed_notification_id(NotificationId(60)));
  vector<NotificationGroupKey> split_keys;
  shared.message_notification_group_.add_group_key_if_changed(split_keys, dialog(5));
  shared.mention_notification_group_.add_group_key_if_changed(split_keys, dialog(5));
  write(5, std::move(split_keys));
  CHECK(idx.get_notification_group(moved).ok().dialog_id == dialog(5));
  CHECK(idx.get_notification_group(id(30)).ok().dialog_id == dialog(5));
  // With a message group already on screen, retain its ID and give only the mention slot a new ID.
  Info warm{NotificationGroupInfo(id(40)), NotificationGroupInfo(id(40))};
  m.dialogs.emplace(6, MessagesManager::Dialog{dialog(6), &warm});
  warm.mentions = {{NotificationId(91), 110}};
  m.get_dialog(dialog(6))->unread_mention_count = 1;
  nm.groups_.emplace(key(40, 6, 100), NotificationManager::Group{messages_type, {{NotificationId(90), 100}}, {}});
  auto moved_mention = m.get_dialog_notification_group_id(m.get_dialog(dialog(6)), mentions_type);
  CHECK(moved_mention.is_valid() && moved_mention != id(40) &&
        warm.message_notification_group_.get_group_id() == id(40));
  CHECK(nm.get_group(id(40))->second.notifications[0].notification_id == NotificationId(90));
  CHECK(nm.get_group(moved_mention)->second.notifications[0].notification_id == NotificationId(91));
  CHECK(!nm.load_group_force(id(40), dialog(6), mentions_type));
  // A call reservation on the same chat is a different owner, despite the matching dialog ID.
  wrong.message_notification_group_.assign_group_id(id(12));
  m.notification_group_id_to_dialog_id_[id(12)] = dialog(2);
  nm.groups_.emplace(key(12, 2, 75), NotificationManager::Group{calls_type, {{NotificationId(75), 75}}, {}});
  CHECK(nm.can_use_notification_group(id(12), dialog(2), calls_type));
  CHECK(!nm.can_use_notification_group(id(12), dialog(2), messages_type));
  auto moved_message = m.get_dialog_notification_group_id(m.get_dialog(dialog(2)), messages_type);
  CHECK(moved_message.is_valid() && moved_message != id(12));
  CHECK(nm.get_group(id(12))->second.notifications[0].notification_id == NotificationId(75));
  // The normal empty secret-chat slot can change type. A pending or visible group cannot.
  DialogId secret(SecretChatId(5));
  auto secret_type = NotificationGroupType::SecretChat;
  auto &secret_group = nm.groups_[NotificationGroupKey{id(45), secret, 0}];
  secret_group.type = messages_type;
  CHECK(nm.can_use_notification_group(id(45), secret, secret_type));
  secret_group.pending_notifications.push_back(1);
  CHECK(!nm.can_use_notification_group(id(45), secret, secret_type));
  // Delivery-time validation is shared by queued clearing, count changes, edits, and channel difference.
  CHECK(nm.can_apply_message_group_update(id(40), dialog(6), false));
  CHECK(!nm.can_apply_message_group_update(id(40), dialog(6), true));
  CHECK(!nm.can_apply_message_group_update(id(40), dialog(2), false));
  CHECK(!nm.can_apply_message_group_update(id(12), dialog(2), false));
  CHECK(!nm.can_apply_message_group_update(id(999), dialog(6), false));
  send_message_group_action(dialog(6), false, &NotificationManager::record_count, id(40), 4);
  CHECK(actions.size() == 1 && nm.delivered_counts.empty());
  auto &warm_projection = nm.get_group(id(40))->second;
  warm_projection.type = mentions_type;
  actions.front()();
  actions.clear();
  CHECK(nm.delivered_counts.empty());
  send_message_group_action(dialog(6), true, &NotificationManager::record_count, id(40), 2);
  actions.front()();
  actions.clear();
  CHECK((nm.delivered_counts == std::vector<int>{2}));
  // A delayed close of a secret chat may only recycle its last, empty and unclaimed group.
  auto latest = nm.current_notification_group_id_;
  auto projected = nm.get_group(latest);
  CHECK(projected != nm.groups_.end());
  nm.try_reuse_notification_group_id(latest, secret);
  CHECK(nm.get_group(latest) != nm.groups_.end());  // a live owner still claims the ID
  m.notification_group_id_to_dialog_id_.erase(latest);
  nm.try_reuse_notification_group_id(latest, secret);
  CHECK(nm.get_group(latest) != nm.groups_.end());  // projected dialog differs
  nm.running_get_chat_difference_.insert(latest.get());
  nm.try_reuse_notification_group_id(latest, dialog(2));
  CHECK(nm.get_group(latest) != nm.groups_.end());
  nm.running_get_chat_difference_.erase(latest.get());
  nm.pending_updates_.insert(latest.get());
  nm.try_reuse_notification_group_id(latest, dialog(2));
  CHECK(nm.get_group(latest) != nm.groups_.end());
  nm.pending_updates_.erase(latest.get());
  projected->second.is_being_loaded_from_database = true;
  nm.try_reuse_notification_group_id(latest, dialog(2));
  CHECK(nm.get_group(latest) != nm.groups_.end());
  projected->second.is_being_loaded_from_database = false;
  projected->second.pending_notifications.push_back(1);
  nm.try_reuse_notification_group_id(latest, dialog(2));
  CHECK(nm.get_group(latest) != nm.groups_.end());
  projected->second.pending_notifications.clear();
  nm.call_notification_group_ids_.push_back(latest);
  nm.try_reuse_notification_group_id(latest, dialog(2));
  CHECK(nm.get_group(latest) != nm.groups_.end());
  nm.call_notification_group_ids_.pop_back();
  write(3, {key(latest.get(), 3, 42)});
  nm.try_reuse_notification_group_id(latest, dialog(2));
  CHECK(nm.current_notification_group_id_ == latest);
  write(3, {key(latest.get(), 0, 0)});
  nm.try_reuse_notification_group_id(latest, dialog(2));
  CHECK(nm.get_group(latest) == nm.groups_.end() && nm.current_notification_group_id_.get() == latest.get() - 1);
  // A failed reservation must neither publish an identifier nor move the saved counter.
  auto saved_before_failure = global.saved;
  writes.exec("DROP TABLE notification_groups").ensure();
  CHECK(!nm.get_next_notification_group_id().is_valid() && global.saved == saved_before_failure);
}
}  // namespace fixture
int main(int argc, char** argv) {
  CHECK(argc == 2);
  fixture::run(argv[1]);
  puts(
      "PASS notification allocation, verified owners, deferred repair, pages, recycle, saved notification "
      "watermarks, cold and active same-dialog type collisions, queued mutations, calls and safe secret-chat retirement");
}
