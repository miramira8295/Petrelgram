import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const pages = 'entry/src/main/ets/pages/';
const read = path => readFileSync(pages + path + '.ets', 'utf8');

function methods(page, names) {
  return names.map(name => {
    const at = page.indexOf('  private ' + name + '(');
    assert.notEqual(at, -1, name);
    return page.slice(at, page.indexOf('\n  }', at) + 4);
  }).join('\n');
}

function probe(body, globals = {}) {
  const js = ts.transpileModule('class Page {' + body + '} new Page()', {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText;
  return vm.runInNewContext(js, globals);
}

test('chat stack going back to its navigation bar clears the visible chat even without pathInfo', () => {
  const source = read('chatlist/ChatListPage');
  const start = source.indexOf('this.chatStack.setInterception({');
  assert.notEqual(start, -1);
  const end = source.indexOf('\n    });', start);
  const page = probe('bind() {' + source.slice(start, end + '\n    });'.length) + '}', {
    CHAT_DEST_NAME: 'Chat', FORUM_TOPICS_DEST_NAME: 'Topics', DIRECT_MESSAGES_TOPICS_DEST_NAME: 'Direct'
  });
  let interceptor;
  page.chatStack = { setInterception(value) { interceptor = value; } };
  page.bind();
  for (const destination of [null, undefined, {}, 'NavBar', { pathInfo: { name: 'Settings' } }]) {
    page.openChatId = 123;
    interceptor.didShow({}, destination);
    assert.equal(page.openChatId, 0);
  }
  for (const name of ['Chat', 'Topics', 'Direct']) {
    interceptor.didShow({}, { pathInfo: { name, param: { chatId: 42 } } });
    assert.equal(page.openChatId, 42);
  }
});

test('chat list callbacks tolerate detached scrollers and still report real offsets', () => {
  const main = probe(methods(read('chatlist/MainTabBody'), ['archiveOffset', 'finishArchivePull']));
  main.listStartInset = () => 7;
  main.archiveExtent = () => 60;
  main.archiveRowShown = () => true;
  main.clearArchiveHint = () => {};
  let target;
  main.archiveGesture = { release(y, height) { target = [y, height]; return null; } };
  main.listScroller = { currentOffset: () => undefined };
  assert.equal(main.archiveOffset(), undefined);
  main.finishArchivePull(false);
  assert.deepEqual(target, [60, 60]);
  main.listScroller.currentOffset = () => ({ yOffset: 23 });
  assert.equal(main.archiveOffset(), 30);

  const list = probe(methods(read('chatlist/ChatListView'), ['reportFolderBarScroll']));
  const events = [];
  list.onScrollForFolderBar = (delta, top) => events.push([delta, top]);
  list.listScroller = { currentOffset: () => undefined };
  list.reportFolderBarScroll(1);
  for (const yOffset of [0, 48]) {
    list.listScroller.currentOffset = () => ({ yOffset });
    list.reportFolderBarScroll(5);
  }
  assert.deepEqual(events, [[5, true], [5, false]]);
});

test('a late profile scroll leaves the previous pin state intact until a measured offset is available', () => {
  for (const file of ['profile/ProfilePage', 'profile/ChatProfilePage']) {
    const page = probe(methods(read(file), ['handlePageScroll']));
    const measured = [];
    page.updateTabsPinned = value => measured.push(value);
    page.canMorphAvatar = () => false;
    page.pageScroller = { currentOffset: () => undefined };
    page.handlePageScroll();
    page.pageScroller.currentOffset = () => ({ yOffset: 35 });
    page.handlePageScroll();
    assert.deepEqual(measured, [35]);
  }
});
