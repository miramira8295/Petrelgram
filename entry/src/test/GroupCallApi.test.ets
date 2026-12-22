import { describe, it, expect } from '@ohos/hypium';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdObject, TdBridge } from '../main/ets/tdkit/TdTypes';
import {
  getGroupCallStreams, getVideoChatInviteLink, getVideoChatRtmpUrl, joinVideoChat,
  replaceVideoChatRtmpUrl, setVideoChatTitle, toggleGroupCallAreMessagesAllowed,
  toggleVideoChatMuteNewParticipants
} from '../main/ets/tdkit/GroupCallApi';

class FakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }
}
function extraOf(json: string): string {
  const o = JSON.parse(json) as TdObject;
  return o['@extra'] as string;
}

export default function groupCallApiTest() {
  describe('GroupCallApi', () => {
    it('getGroupCallStreams_parses_streams', 0, async () => {
      const b = new FakeBridge(); const c = new TdClient(b); c.start();
      const p = getGroupCallStreams(c, 42);
      const extra = extraOf(b.sent[0]);
      const s0: TdObject = { '@type': 'groupCallStream', 'channel_id': 1, 'scale': 0, 'time_offset': 20000 };
      const resp: TdObject = { '@type': 'groupCallStreams', 'streams': [s0], '@extra': extra };
      b.onReceive(JSON.stringify(resp));
      const streams = await p;
      expect(streams.length).assertEqual(1);
      expect(streams[0].channelId).assertEqual(1);
      expect(streams[0].scale).assertEqual(0);
      expect(streams[0].timeOffset).assertEqual(20000);
    });

    it('getGroupCallStreams_sends_correct_request', 0, async () => {
      const b = new FakeBridge(); const c = new TdClient(b); c.start();
      getGroupCallStreams(c, 42);
      const req = JSON.parse(b.sent[0]) as TdObject;
      expect(req['@type']).assertEqual('getGroupCallStreams');
      expect(req['group_call_id']).assertEqual(42);
    });

    it('joinVideoChat_returns_text_and_sends_params', 0, async () => {
      const b = new FakeBridge(); const c = new TdClient(b); c.start();
      const p = joinVideoChat(c, 42, 0, '', true);
      const req = JSON.parse(b.sent[0]) as TdObject;
      expect(req['@type']).assertEqual('joinVideoChat');
      const jp = req['join_parameters'] as TdObject;
      expect(jp['is_muted']).assertEqual(true);
      expect(jp['is_my_video_enabled']).assertEqual(false);
      const extra = req['@extra'] as string;
      b.onReceive(JSON.stringify({ '@type': 'text', 'text': 'JOINRESP', '@extra': extra } as TdObject));
      const text = await p;
      expect(text).assertEqual('JOINRESP');
    });

    it('getVideoChatRtmpUrl_parses_url_and_key', 0, async () => {
      const b = new FakeBridge(); const c = new TdClient(b); c.start();
      const p = getVideoChatRtmpUrl(c, -100123);
      const req = JSON.parse(b.sent[0]) as TdObject;
      expect(req['@type']).assertEqual('getVideoChatRtmpUrl');
      expect(req['chat_id']).assertEqual(-100123);
      const extra = req['@extra'] as string;
      b.onReceive(JSON.stringify({
        '@type': 'rtmpUrl', 'url': 'rtmps://live.example/app', 'stream_key': 'sec_key', '@extra': extra
      } as TdObject));
      const res = await p;
      expect(res.url).assertEqual('rtmps://live.example/app');
      expect(res.streamKey).assertEqual('sec_key');
    });

    it('replaceVideoChatRtmpUrl_parses_new_key', 0, async () => {
      const b = new FakeBridge(); const c = new TdClient(b); c.start();
      const p = replaceVideoChatRtmpUrl(c, -100456);
      const req = JSON.parse(b.sent[0]) as TdObject;
      expect(req['@type']).assertEqual('replaceVideoChatRtmpUrl');
      expect(req['chat_id']).assertEqual(-100456);
      const extra = req['@extra'] as string;
      b.onReceive(JSON.stringify({
        '@type': 'rtmpUrl', 'url': 'rtmps://live.example/app2', 'stream_key': 'new_key', '@extra': extra
      } as TdObject));
      const res = await p;
      expect(res.url).assertEqual('rtmps://live.example/app2');
      expect(res.streamKey).assertEqual('new_key');
    });

    it('setVideoChatTitle_sends_payload', 0, async () => {
      const b = new FakeBridge(); const c = new TdClient(b); c.start();
      const p = setVideoChatTitle(c, 77, 'Evening Stream');
      const req = JSON.parse(b.sent[0]) as TdObject;
      expect(req['@type']).assertEqual('setVideoChatTitle');
      expect(req['group_call_id']).assertEqual(77);
      expect(req['title']).assertEqual('Evening Stream');
      b.onReceive(JSON.stringify({ '@type': 'ok', '@extra': req['@extra'] as string } as TdObject));
      await p;
    });

    it('toggleGroupCallAreMessagesAllowed_sends_payload', 0, async () => {
      const b = new FakeBridge(); const c = new TdClient(b); c.start();
      const p = toggleGroupCallAreMessagesAllowed(c, 88, false);
      const req = JSON.parse(b.sent[0]) as TdObject;
      expect(req['@type']).assertEqual('toggleGroupCallAreMessagesAllowed');
      expect(req['group_call_id']).assertEqual(88);
      expect(req['are_messages_allowed']).assertEqual(false);
      b.onReceive(JSON.stringify({ '@type': 'ok', '@extra': req['@extra'] as string } as TdObject));
      await p;
    });

    it('toggleVideoChatMuteNewParticipants_sends_payload', 0, async () => {
      const b = new FakeBridge(); const c = new TdClient(b); c.start();
      const p = toggleVideoChatMuteNewParticipants(c, 99, true);
      const req = JSON.parse(b.sent[0]) as TdObject;
      expect(req['@type']).assertEqual('toggleVideoChatMuteNewParticipants');
      expect(req['group_call_id']).assertEqual(99);
      expect(req['mute_new_participants']).assertEqual(true);
      b.onReceive(JSON.stringify({ '@type': 'ok', '@extra': req['@extra'] as string } as TdObject));
      await p;
    });

    it('getVideoChatInviteLink_parses_url', 0, async () => {
      const b = new FakeBridge(); const c = new TdClient(b); c.start();
      const p = getVideoChatInviteLink(c, 101, true);
      const req = JSON.parse(b.sent[0]) as TdObject;
      expect(req['@type']).assertEqual('getVideoChatInviteLink');
      expect(req['group_call_id']).assertEqual(101);
      expect(req['can_self_unmute']).assertEqual(true);
      b.onReceive(JSON.stringify({
        '@type': 'httpUrl', 'url': 'https://t.me/+liveinvite', '@extra': req['@extra'] as string
      } as TdObject));
      const url = await p;
      expect(url).assertEqual('https://t.me/+liveinvite');
    });
  });
}
