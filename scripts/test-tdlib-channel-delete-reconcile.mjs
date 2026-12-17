import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';

const patchPath = 'scripts/tdlib-channel-delete-reconcile.patch';
assert.ok(fs.existsSync(patchPath), 'Missing tdlib-channel-delete-reconcile.patch');
const patch = fs.readFileSync(patchPath, 'utf8');

// 1. on_get_channel_dialog handles last_message_id <= d->last_new_message_id without decrementing last_new_message_id
assert.ok(
  patch.includes('} else if (!td_->auth_manager_->is_bot() && d->last_new_message_id.is_valid()) {\n+    delete_stale_channel_tail_messages(d, last_message_id);'),
  'on_get_channel_dialog must reconcile stale tail messages when last_message_id <= last_new_message_id'
);
assert.ok(
  !patch.includes('+    d->last_new_message_id = last_message_id') &&
    !patch.includes('+    set_dialog_last_new_message_id(d, last_message_id'),
  'Patch must never decrement or overwrite d->last_new_message_id when top_message regresses'
);
assert.ok(
  patch.includes('+  last_channel_tail_verify_time_.erase(dialog_id);'),
  'channelDifferenceTooLong path must clear cooldown so tail verification runs after recovery'
);

// 2. delete_stale_channel_tail_messages covers memory + SQLite tail & uses do_delete_dialog_messages
assert.ok(patch.includes('+void MessagesManager::delete_stale_channel_tail_messages(Dialog *d, MessageId server_last_message_id)'),
  'Missing delete_stale_channel_tail_messages definition'
);
assert.ok(
  patch.includes('+  auto mem_ids = d->ordered_messages.find_newer_messages(server_last_message_id);') &&
    patch.includes('+    if (auto *message_db = G()->td_db()->get_message_db_sync())') &&
    patch.includes('+  do_delete_dialog_messages(d, stale_ids, false, "on_get_channel_dialog_stale_tail");'),
  'delete_stale_channel_tail_messages must clean both ordered_messages and SQLite via do_delete_dialog_messages'
);

// 3. after_get_channel_difference triggers throttled server tail verification for open channels
assert.ok(
  patch.includes('+  if (success && d != nullptr && have_access && d->open_count > 0 && !td_->auth_manager_->is_bot()) {\n+    maybe_verify_channel_tail_messages_on_server(dialog_id);\n+  }'),
  'after_get_channel_difference must trigger maybe_verify_channel_tail_messages_on_server with access/open guards'
);
assert.ok(
  patch.includes('+  static constexpr double CHANNEL_TAIL_VERIFY_COOLDOWN = 120.0;') &&
    patch.includes('+  static constexpr int32 CHANNEL_TAIL_VERIFY_LIMIT = 30;') &&
    patch.includes('+      td_->dialog_manager_->is_monoforum_channel(dialog_id)') &&
    patch.includes('+  if (d == nullptr || d->open_count == 0 || d->is_empty || is_dialog_sponsored(d) ||') &&
    patch.includes('+    G()->td_db()->get_message_db_async()->get_messages(') &&
    patch.includes('+  LOG(INFO) << "Petrelgram verify channel tail messages on server: count=" << full_ids.size()') &&
    patch.includes('+  get_messages_from_server(std::move(full_ids), Promise<Unit>(), "verify_channel_tail_messages");'),
  'Channel tail verifier must enforce cooldown, limit, guards, async DB query, and verify-tdlib marker'
);

// 4. Destructor cleans up last_channel_tail_verify_time_
assert.ok(
  patch.includes('+      expected_channel_pts_, expected_channel_max_message_id_, last_channel_tail_verify_time_,'),
  'MessagesManager destructor must clean up last_channel_tail_verify_time_'
);

// 5. Build and verification wiring
const buildSh = fs.readFileSync('scripts/build-tdlib.sh', 'utf8');
assert.ok(buildSh.includes('tdlib-channel-delete-reconcile.patch'), 'build-tdlib.sh must apply tdlib-channel-delete-reconcile.patch');

const verifyCmake = fs.readFileSync('scripts/verify-tdlib.cmake', 'utf8');
assert.ok(
  verifyCmake.includes('tdlib-channel-delete-reconcile.patch') &&
    verifyCmake.includes('Petrelgram verify channel tail messages on server'),
  'verify-tdlib.cmake must hash tdlib-channel-delete-reconcile.patch and check its binary marker'
);

const cmakeLists = fs.readFileSync('entry/src/main/cpp/CMakeLists.txt', 'utf8');
assert.ok(
  cmakeLists.includes('tdlib-channel-delete-reconcile.patch'),
  'entry/src/main/cpp/CMakeLists.txt must list tdlib-channel-delete-reconcile.patch in CMAKE_CONFIGURE_DEPENDS'
);

// 6. Verify packaged libtdjson.so against verify-tdlib.cmake when present
const libPath = 'entry/libs/arm64-v8a/libtdjson.so';
if (fs.existsSync(libPath)) {
  execFileSync('cmake', [`-DTDJSON_LIBRARY=${libPath}`, '-P', 'scripts/verify-tdlib.cmake'], {
    stdio: 'pipe'
  });
}

console.log('tdlib channel delete reconcile test: PASS');
