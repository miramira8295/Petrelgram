import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
const ts=(await import(process.env.TYPESCRIPT_MODULE||'typescript')).default;
let current;
const routes=[],errors=[];
const ctx=vm.createContext({Number, getTdClient:()=>current,
 navigateToChat:async(p,o)=>routes.push(['chat',p,o]),
 navigateToDirectMessagesTopics:(p,o)=>routes.push(['topics',p,o]),
 showToast:s=>errors.push(s),str:s=>s,logW:()=>{},logE:()=>{}});
function load(file,names){
 const source=fs.readFileSync('entry/src/main/ets/'+file,'utf8')
 .replace(/^import\s[\s\S]*?;\r?\n/gm,'').replace(/\bexport /g,'').replace(/@(ObservedV2|Trace)\s*/g,'');
 vm.runInContext(ts.transpileModule(source+names.map(n=>`\nglobalThis.${n}=${n};`).join(''),
 {compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText,ctx);
}
load('pages/chat/ChannelDirectMessagesSession.ets',['ChannelDirectMessagesSession']);
function client(){
 const pending=[],listeners=new Set();
 return {pending,listeners,send:r=>new Promise((resolve,reject)=>pending.push({r,resolve,reject})),
 onUpdate:(t,fn)=>{assert.equal(t,'updateSupergroupFullInfo');listeners.add(fn);return()=>listeners.delete(fn);},
 emit:(id,info)=>{for(const fn of listeners)fn({supergroup_id:id,supergroup_full_info:info});}};
}
const flush=async()=>{for(let i=0;i<8;i++)await Promise.resolve();};
const group=(id,enabled=true)=>({id,is_channel:true,has_direct_messages_group:enabled});
const info=id=>({direct_messages_chat_id:id,linked_chat_id:-777});
current=client();const a=current,s=new ctx.ChannelDirectMessagesSession();
s.sync(a,-100,group(100));
assert.equal(a.pending[0].r['@type'],'getSupergroupFullInfo');
for(let i=0;i<1000;i++)s.sync(a,-100,group(100));
assert.equal(a.pending.length,1,'stable updates must not refetch');assert.equal(a.listeners.size,1);
a.emit(100,info(-200));assert.equal(s.targetChatId,-200);
a.pending.shift().resolve(info(-201));await flush();assert.equal(s.targetChatId,-200,'late read cannot undo update');
a.emit(999,info(-999));assert.equal(s.targetChatId,-200);
let opening=s.open();s.open();assert.equal(a.pending.length,1,'double click shares in-flight open');
a.emit(100,{...info(-200),description:'Updated description'}); // unrelated full-info must not swallow a tap
a.pending.shift().resolve({id:-200,title:'Inbox',type:{'@type':'chatTypeSupergroup',supergroup_id:200}});await flush();
a.pending.shift().resolve({is_direct_messages_group:true,is_administered_direct_messages_group:false});await opening;
assert.equal(routes[0][0],'chat');assert.equal(routes[0][1].chatId,-200);assert.equal(routes[0][2],'content');
opening=s.open();a.pending.shift().resolve({id:-200,type:{'@type':'chatTypeSupergroup',supergroup_id:200}});await flush();
a.pending.shift().resolve({is_direct_messages_group:true,is_administered_direct_messages_group:true});await opening;
assert.equal(routes[1][0],'topics');
opening=s.open();const late=a.pending.shift();a.emit(100,info(0));late.resolve({id:-200});await opening;
assert.equal(routes.length,2,'disabled destination cannot navigate');assert.equal(s.targetChatId,0);
a.emit(100,{linked_chat_id:-777});assert.equal(s.targetChatId,0,'discussion is not private messages');
a.emit(100,info(-100));assert.equal(s.targetChatId,0,'no self loop');
a.emit(100,info(-200));s.sync(a,-100,group(100,false));assert.equal(s.targetChatId,0);assert.equal(a.listeners.size,0);
s.sync(a,-100,group(100));const old=a.pending.shift();s.sync(a,-300,group(300));
old.resolve(info(-200));a.pending.shift().resolve(info(-400));await flush();assert.equal(s.targetChatId,-400);
s.sync(a,-500,{id:500,is_channel:false,has_direct_messages_group:true});assert.equal(s.targetChatId,0);
s.sync(a,-100,group(100));const disposed=a.pending.shift();s.dispose();disposed.resolve(info(-200));await flush();assert.equal(s.targetChatId,0);
s.sync(a,-100,group(100));const account=a.pending.shift();current=client();account.resolve(info(-200));await flush();assert.equal(s.targetChatId,0);
s.sync(current,-100,group(100));current.pending.shift().reject(new Error('offline'));await flush();assert.equal(s.targetChatId,0);
current.emit(100,info(-200));opening=s.open();current.pending.shift().resolve({id:-200,type:{'@type':'chatTypePrivate'}});await opening;
assert.equal(routes.length,2);assert.equal(errors.length,1);s.dispose();
// Exercise the actual membership controller: channel metadata corrects a stale
// group classification without granting posting rights; only subscriber DMs skip join.
load('util/chatPermissions.ets',['allPermissions']);
load('util/sendPermissions.ets',['effectiveSendPermissions','anySendPermission']);
load('util/membershipState.ets',['membershipStateOf']);
load('pages/chat/MembershipSession.ets',['MembershipSession']);
let channel=false,state='',targetGroups=0,threadRoot=0;
const membership=new ctx.MembershipSession();
const host={chatId:()=>-100,threadRootId:()=>threadRoot,isChannel:()=>channel,client:()=>current,
 setIsChannel:v=>channel=v,setIsGroup:()=>{},commitTimelineSnapshot:()=>{},
 setMembershipState:v=>state=v,setJoiningChat:()=>{},closeComposerSurfaces:()=>{},
 onSupergroup:()=>targetGroups++};
membership.bind(host);
// Prime context before applySupergroup, like getChat does in refresh().
membership.refresh();current.pending.shift().resolve({type:{'@type':'chatTypeSupergroup',supergroup_id:100,is_channel:false}});await flush();
current.pending.shift().resolve({...group(100),status:{'@type':'chatMemberStatusMember'}});await flush();
assert.equal(channel,true);assert.equal(state,'readonly');assert.equal(targetGroups,1);
membership.applySupergroup({id:100,is_channel:false,is_direct_messages_group:true,
 is_administered_direct_messages_group:false,join_to_send_messages:false,status:{'@type':'chatMemberStatusLeft'}});
assert.equal(state,'writable');
membership.applySupergroup({id:100,is_channel:false,join_to_send_messages:false,status:{'@type':'chatMemberStatusLeft'}});
assert.equal(state,'joinable','ordinary groups retain join semantics');
threadRoot=888;
membership.applySupergroup({id:100,is_channel:false,join_to_send_messages:false,status:{'@type':'chatMemberStatusLeft'}});
assert.equal(state,'writable','comment threads allow sending without joining when join_to_send_messages is false');
assert.equal(membership.canLeaveChat(),false,'non-member commenter is not offered Leave Group');
threadRoot=0;
membership.applySupergroup({id:100,is_channel:false,is_direct_messages_group:true,
 join_to_send_messages:false,status:{'@type':'chatMemberStatusBanned'}});assert.equal(state,'blocked');
membership.dispose();
console.log('channel direct messages: PASS (routing, permissions, live updates, stale reads, O(1) refresh)');

// DirectMessagesTopicStore + DirectMessagesTopicHub regression replay (Review 2026-12-22)
const dmCtx = vm.createContext({
  Number, Math, Map, Set, Array, Promise, Error,
  str: s => s, logE: () => {}, logW: () => {}
});
function loadDm(file, names) {
  const source = fs.readFileSync('entry/src/main/ets/' + file, 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');
  vm.runInContext(ts.transpileModule(source + names.map(n => `\nglobalThis.${n}=${n};`).join(''),
    { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText, dmCtx);
}
loadDm('store/ChatEntry.ets', ['compareOrderDesc', 'computeInitials']);
loadDm('util/formatPreview.ets', ['formatPreview']);
loadDm('store/DirectMessagesTopicStore.ets', ['DirectMessagesTopicStore', 'DirectMessagesTopicHub']);
function createDmClient() {
  const pending = [], listeners = new Map();
  return {
    pending,
    send: r => new Promise((resolve, reject) => pending.push({ r, resolve, reject })),
    onUpdate: (t, fn) => {
      let set = listeners.get(t);
      if (!set) { set = new Set(); listeners.set(t, set); }
      set.add(fn);
      return () => set.delete(fn);
    },
    emit: (t, u) => { for (const fn of listeners.get(t) ?? []) fn(u); },
    listenerCount: t => (listeners.get(t)?.size ?? 0)
  };
}
const makeTopic = (chatId, id, order, unread = 0, msgId = 1, sender = { '@type': 'messageSenderUser', user_id: 10 }) => ({
  chat_id: chatId, id, order, unread_count: unread, is_marked_as_unread: false,
  last_read_inbox_message_id: unread > 0 ? 0 : msgId,
  sender_id: sender,
  last_message: { id: msgId, date: 1000, content: { '@type': 'messageText', text: { text: `m${msgId}` } } }
});

// 1. Reopen after 404 end preserves loaded topic 101; partial reopen keeps 101 + adds 102
{
  const c = createDmClient();
  const hub = new dmCtx.DirectMessagesTopicHub(c);
  const store = hub.getStore(-500);
  let snap = { rows: [], state: '', meta: {} };
  const unsub1 = store.subscribe((rows, state, meta) => { snap = { rows, state, meta }; });
  store.open(-500);
  assert.equal(c.pending.shift().r['@type'], 'loadDirectMessagesChatTopics');
  c.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-500, 101, '100') });
  await flush();
  assert.equal(c.pending[0].r['@type'], 'getUser'); c.pending.shift().resolve({ id: 10, first_name: 'Alice' });
  store.loadMore(); // wait — still loading first page, ignore
  assert.equal(snap.rows.map(r => r.id).join(','), '101');
  // Resolve first page, then 404 end
  store.detachUi(); unsub1();
  // Reopen while first page hadn't settled yet -> finish cleanly via fresh open on another hub
  hub.dispose();

  const c2 = createDmClient();
  const hub2 = new dmCtx.DirectMessagesTopicHub(c2);
  const s2 = hub2.getStore(-600);
  let snap2 = { rows: [], state: '', meta: {} };
  let off2 = s2.subscribe((rows, state, meta) => { snap2 = { rows, state, meta }; });
  s2.open(-600);
  const req1 = c2.pending.shift();
  c2.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-600, 101, '100') });
  req1.reject({ code: 404, message: 'Not Found' });
  await flush();
  c2.pending.shift().resolve({ id: 10, first_name: 'Alice' }); await flush();
  assert.equal(snap2.rows.map(r => r.id).join(','), '101');
  assert.equal(snap2.meta.allLoaded, true);
  s2.detachUi(); off2();
  // Reopen same chat after exit: 101 preserved, no extra loadMore!
  const s2Again = hub2.getStore(-600);
  off2 = s2Again.subscribe((rows, state, meta) => { snap2 = { rows, state, meta }; });
  s2Again.open(-600); await flush();
  assert.equal(c2.pending.length, 0);
  assert.equal(snap2.rows.map(r => r.id).join(','), '101');
  assert.equal(snap2.meta.allLoaded, true);
  // Partial reopen: 101 kept + passive 102 added
  c2.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-600, 102, '200') }); await flush();
  assert.equal(snap2.rows.map(r => r.id).join(','), '102,101');
  // Revocation clears cache and notifies revoked=true
  hub2.registerSupergroup(-600, 600);
  c2.emit('updateSupergroup', { supergroup: { id: 600, is_administered_direct_messages_group: false } });
  await flush();
  assert.equal(snap2.meta.revoked, true);
  assert.equal(snap2.rows.length, 0);
  hub2.dispose();

  // Passive push BEFORE first open() still triggers initial loadDirectMessagesChatTopics
  const c3 = createDmClient();
  const hub3 = new dmCtx.DirectMessagesTopicHub(c3);
  let snap3 = { rows: [], state: '', meta: {} };
  c3.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-601, 201, '100') });
  const s3 = hub3.getStore(-601);
  s3.subscribe((rows, state, meta) => { snap3 = { rows, state, meta }; });
  s3.open(-601);
  assert.equal(c3.pending[0].r['@type'], 'getUser');
  assert.equal(c3.pending[1].r['@type'], 'loadDirectMessagesChatTopics');
  assert.equal(snap3.rows.map(r => r.id).join(','), '201');
  // detachUi() while getUser is in-flight clears identityRequested so reopen retries
  const oldUserReq = c3.pending.shift();
  const initLoadReq = c3.pending.shift();
  s3.detachUi();
  oldUserReq.resolve({ id: 10, first_name: 'Old' });
  initLoadReq.reject({ code: 404, message: 'done' });
  await flush();
  s3.open(-601);
  assert.equal(c3.pending[0].r['@type'], 'getUser');
  c3.pending.shift().resolve({ id: 10, first_name: 'Alice Reopened' });
  c3.pending.shift().reject({ code: 404, message: 'done' });
  await flush();
  assert.equal(snap3.rows[0].title, 'Alice Reopened');
  hub3.dispose();
}

// 2. Empty inbox probes once for 404; removing last row before end keeps allLoaded=false
{
  const c = createDmClient();
  const s = new dmCtx.DirectMessagesTopicStore(c);
  let snap = { rows: [], state: '', meta: {} };
  s.subscribe((rows, state, meta) => { snap = { rows, state, meta }; });
  s.open(-700);
  c.pending.shift().resolve({}); await flush(); // ok with 0 rows triggers 1 probe
  assert.equal(c.pending.length, 1);
  c.pending.shift().reject({ code: 404, message: 'done' }); await flush();
  assert.equal(snap.meta.allLoaded, true);
  assert.equal(snap.rows.length, 0);
  s.close();

  const c2 = createDmClient();
  const s2 = new dmCtx.DirectMessagesTopicStore(c2);
  s2.subscribe((rows, state, meta) => { snap = { rows, state, meta }; });
  s2.open(-701);
  c2.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-701, 101, '100') });
  c2.pending.shift().resolve({}); await flush();
  c2.pending.shift().resolve({ id: 10, first_name: 'Alice' }); await flush();
  c2.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-701, 101, '0') }); await flush();
  assert.equal(snap.rows.length, 0);
  assert.equal(snap.meta.allLoaded, false);
  // Load more failure when hasLoadedOnce keeps state=ready & loadMoreError=true
  s2.loadMore();
  c2.pending.shift().reject({ code: 500, message: 'boom' }); await flush();
  assert.equal(snap.state, 'ready');
  assert.equal(snap.meta.loadMoreError, true);
  s2.close();
}

// 3. Stale getDirectMessagesChatTopic cannot overwrite push or resurrect deleted row
{
  const c = createDmClient();
  const s = new dmCtx.DirectMessagesTopicStore(c);
  let snap = { rows: [], state: '', meta: {} };
  s.subscribe((rows, state, meta) => { snap = { rows, state, meta }; });
  s.open(-800);
  c.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-800, 101, '100', 0, 100) });
  c.pending.shift().resolve({}); await flush();
  c.pending.shift().resolve({ id: 10, first_name: 'Alice' }); await flush();
  const refreshP = s.refreshTopic(101);
  const refreshReq = c.pending.shift();
  c.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-800, 101, '200', 1, 102) });
  refreshReq.resolve(makeTopic(-800, 101, '100', 0, 100));
  await refreshP; await flush();
  assert.equal(snap.rows[0].lastMessageText, 'm102');
  assert.equal(snap.rows[0].unreadCount, 1);

  const refreshP2 = s.refreshTopic(101);
  const refreshReq2 = c.pending.shift();
  c.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-800, 101, '0', 0, 102) });
  refreshReq2.resolve(makeTopic(-800, 101, '100', 0, 100));
  await refreshP2; await flush();
  assert.equal(snap.rows.length, 0);
  s.close();
}

// 4. Avatar race (4 -> 5 rejects late file4) + unrelated user triggers 0 downloadFile
{
  const c = createDmClient();
  const s = new dmCtx.DirectMessagesTopicStore(c);
  let snap = { rows: [], state: '', meta: {} };
  s.subscribe((rows, state, meta) => { snap = { rows, state, meta }; });
  s.open(-900);
  c.emit('updateDirectMessagesChatTopic', { topic: makeTopic(-900, 101, '100') });
  c.pending.shift().resolve({}); await flush();
  const userReq = c.pending.shift();
  // Unrelated user with photo must not trigger downloadFile
  c.emit('updateUser', { user: { id: 999, first_name: 'Other', profile_photo: { small: { id: 99, local: { is_downloading_completed: false, path: '' } } } } });
  assert.equal(c.pending.filter(p => p.r['@type'] === 'downloadFile').length, 0);
  userReq.resolve({ id: 10, first_name: 'Alice', profile_photo: { small: { id: 4, local: { is_downloading_completed: false, path: '' } } } });
  await flush();
  const dl4 = c.pending.shift(); assert.equal(dl4.r.file_id, 4);
  c.emit('updateUser', { user: { id: 10, first_name: 'Alice', profile_photo: { small: { id: 5, local: { is_downloading_completed: false, path: '' } } } } });
  await flush();
  const dl5 = c.pending.shift(); assert.equal(dl5.r.file_id, 5);
  dl5.resolve({ id: 5, local: { is_downloading_completed: true, path: '/file5' } }); await flush();
  assert.equal(snap.rows[0].avatarPath, '/file5');
  dl4.resolve({ id: 4, local: { is_downloading_completed: true, path: '/file4' } }); await flush();
  assert.equal(snap.rows[0].avatarPath, '/file5');
  s.close();
}

// 5. Negative topic_id + messageSenderChat negative chat_id calls getChat(-200)
{
  const c = createDmClient();
  const s = new dmCtx.DirectMessagesTopicStore(c);
  let snap = { rows: [], state: '', meta: {} };
  s.subscribe((rows, state, meta) => { snap = { rows, state, meta }; });
  s.open(-950);
  c.emit('updateDirectMessagesChatTopic', {
    topic: makeTopic(-950, -200, '100', 1, 50, { '@type': 'messageSenderChat', chat_id: -200 })
  });
  c.pending.shift().resolve({}); await flush();
  const chatReq = c.pending.shift();
  assert.equal(chatReq.r['@type'], 'getChat');
  assert.equal(chatReq.r.chat_id, -200);
  chatReq.resolve({ id: -200, title: 'Partner Channel' }); await flush();
  assert.equal(snap.rows.length, 1);
  assert.equal(snap.rows[0].id, -200);
  assert.equal(snap.rows[0].title, 'Partner Channel');
  s.close();
}
console.log('direct messages inbox review fixes: PASS (hub persistence, empty probe, stale snapshots, avatar race, negative IDs)');
