import assert from 'node:assert/strict';

const flush = () => new Promise(resolve => setImmediate(resolve));

function openMenu(page) {
  let select;
  page.getUIContext = () => ({
    getPromptAction: () => ({
      showActionMenu: () => new Promise(resolve => { select = index => resolve({ index }); })
    })
  });
  page.showSendOptions();
  assert.equal(typeof select, 'function', 'long press opens the send menu');
  return select;
}

export async function testSendOptions(fixture) {
  const text = '**literal**';
  for (const index of [0, 1, 2]) {
    const f = fixture();
    f.page.composer.clearReply = function () { this.replyToId = 0; };
    f.page.composer.replyToId = 77;
    f.type(text);
    let followed = 0;
    f.page.timeline.armSelfSendFollow = () => ++followed;
    const now = f.nowMs();
    openMenu(f.page)(index);
    await flush();

    const requests = f.requests.filter(request => request['@type'] === 'sendMessage');
    assert.equal(requests.length, 1);
    const message = requests[0];
    assert.equal(message.input_message_content.text.text, 'literal');
    assert.equal(message.input_message_content.text.entities[0].type['@type'], 'textEntityTypeBold');
    assert.equal(message.input_message_content.clear_draft, true);
    assert.equal(message.reply_to.message_id, 77);
    assert.equal(message.options.disable_notification ?? false, index === 0);
    const schedule = message.options.scheduling_state;
    if (index === 0) {
      assert.equal(schedule, undefined);
    } else {
      const tomorrow = new Date(now);
      tomorrow.setDate(tomorrow.getDate() + 1);
      tomorrow.setHours(9, 0, 0, 0);
      assert.equal(schedule['@type'], 'messageSchedulingStateSendAtDate');
      assert.equal(schedule.send_date, index === 1 ? Math.floor(now / 1000) + 3600 : tomorrow.getTime() / 1000);
      assert.equal(followed, 0, 'scheduling must preserve the current history position');
    }
    assert.equal(f.page.draft, '', 'composer accepts the next message while the request is pending');
    f.page.composer.replyToId = 99;
    f.type('next');
    f.advance(1300);
    await f.finish();
    assert.equal(f.toasts.length, 1, 'the chosen send option confirms success');
    assert.equal(f.page.composer.replyToId, 99);
    assert.deepEqual(await f.leaveAndReopen(), ['next', 'next']);
  }

  for (const index of [0, 1]) {
    for (const next of ['', 'newer']) {
      const f = fixture();
      f.type(text);
      openMenu(f.page)(index);
      await flush();
      if (next) { f.type(next); }
      await f.finish(false);
      assert.equal(f.page.draft, next || text);
      assert.deepEqual(await f.leaveAndReopen(), [next || text, next || text]);
    }
  }

  for (const change of [
    page => { page.store = {}; },
    page => { page.forumTopicId = 43; },
    page => { page.composer.editingId = 333; }
  ]) {
    const f = fixture();
    f.type('original');
    const select = openMenu(f.page);
    change(f.page);
    select(0);
    await flush();
    assert.equal(f.requests.some(request => request['@type'] === 'sendMessage'), false);
    assert.equal(f.page.draft, 'original');
  }
}
