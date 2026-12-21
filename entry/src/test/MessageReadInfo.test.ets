import { describe, expect, it } from '@ohos/hypium';
import { TdBridge, TdObject } from '../main/ets/tdkit/TdTypes';
import { TdClient } from '../main/ets/tdkit/TdClient';
import {
  MessageReadInfo, clearReadInfoCache, ensureReadInfo, formatReadDateTime,
  parseMessageReadDate, parseMessageViewers, readInfoCached,
  readInfoDisplayVisible, readInfoInteractive, readInfoMenuLabel
} from '../main/ets/util/messageReadInfo';
import { refreshLocale, setHourCycleForTest, setLocaleForTest } from '../main/ets/util/intlFormat';

class ReadInfoBridge implements TdBridge {
  receive: (json: string) => void = (): void => {};
  requests: TdObject[] = [];
  propsAnswer: TdObject = { '@type': 'messageProperties' };
  readDateAnswer: TdObject = { '@type': 'messageReadDateUnread' };
  viewersAnswer: TdObject = { '@type': 'messageViewers', 'viewers': [] };
  failType: string = '';
  hold: boolean = false;
  private held: TdObject[] = [];

  init(cb: (json: string) => void): void { this.receive = cb; }

  send(json: string): void {
    const req: TdObject = JSON.parse(json) as TdObject;
    this.requests.push(req);
    if (this.hold) {
      this.held.push(req);
      return;
    }
    this.answerOne(req);
  }

  deliverHeld(): void {
    const list: TdObject[] = this.held;
    this.held = [];
    this.hold = false;
    for (const req of list) {
      this.answerOne(req);
    }
  }

  private answerOne(req: TdObject): void {
    const type: string = (req['@type'] as string | undefined) ?? '';
    let result: TdObject;
    if (this.failType === type) {
      result = { '@type': 'error', 'code': 500, 'message': 'FAILED' };
    } else if (type === 'getMessageProperties') {
      result = JSON.parse(JSON.stringify(this.propsAnswer)) as TdObject;
    } else if (type === 'getMessageReadDate') {
      result = JSON.parse(JSON.stringify(this.readDateAnswer)) as TdObject;
    } else if (type === 'getMessageViewers') {
      result = JSON.parse(JSON.stringify(this.viewersAnswer)) as TdObject;
    } else {
      result = { '@type': 'ok' };
    }
    result['@extra'] = req['@extra'];
    this.receive(JSON.stringify(result));
  }
}

function settle(): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => { resolve(); }, 0);
  });
}

function makeClient(bridge: ReadInfoBridge): TdClient {
  const client = new TdClient(bridge);
  client.start();
  return client;
}

export default function messageReadInfoTest() {
  describe('MessageReadInfo', () => {
    it('parseMessageReadDate handles all five TDLib states and invalid dates', 0, () => {
      const read: MessageReadInfo = parseMessageReadDate({ '@type': 'messageReadDateRead', 'read_date': 1700000123 });
      expect(read.kind).assertEqual('read');
      expect(read.readDate).assertEqual(1700000123);
      expect(readInfoDisplayVisible(read)).assertTrue();
      expect(readInfoInteractive(read)).assertFalse();

      const zeroRead: MessageReadInfo = parseMessageReadDate({ '@type': 'messageReadDateRead', 'read_date': 0 });
      expect(zeroRead.kind).assertEqual('none');
      expect(readInfoDisplayVisible(zeroRead)).assertFalse();

      const unread = parseMessageReadDate({ '@type': 'messageReadDateUnread' });
      expect(unread.kind).assertEqual('unread');
      expect(readInfoDisplayVisible(unread)).assertFalse();

      const tooOld = parseMessageReadDate({ '@type': 'messageReadDateTooOld' });
      expect(tooOld.kind).assertEqual('tooOld');
      expect(readInfoDisplayVisible(tooOld)).assertFalse();

      const myPriv = parseMessageReadDate({ '@type': 'messageReadDateMyPrivacyRestricted' });
      expect(myPriv.kind).assertEqual('myPrivacy');
      expect(readInfoDisplayVisible(myPriv)).assertTrue();
      expect(readInfoInteractive(myPriv)).assertTrue();

      const userPriv = parseMessageReadDate({ '@type': 'messageReadDateUserPrivacyRestricted' });
      expect(userPriv.kind).assertEqual('userPrivacy');
      expect(readInfoDisplayVisible(userPriv)).assertFalse();

      expect(parseMessageReadDate(undefined).kind).assertEqual('none');
    });

    it('parseMessageViewers filters invalid ids, deduplicates keeping latest, and sorts desc', 0, () => {
      const viewers: TdObject[] = [
        { 'user_id': 0, 'view_date': 100 } as TdObject,
        { 'user_id': -5, 'view_date': 200 } as TdObject,
        { 'user_id': 11, 'view_date': 300 } as TdObject,
        { 'user_id': 22, 'view_date': 500 } as TdObject,
        { 'user_id': 11, 'view_date': 600 } as TdObject
      ];
      const payload: TdObject = { '@type': 'messageViewers' };
      payload['viewers'] = viewers;
      const parsed = parseMessageViewers(payload);
      expect(parsed.length).assertEqual(2);
      expect(parsed[0].userId).assertEqual(11);
      expect(parsed[0].viewDate).assertEqual(600);
      expect(parsed[1].userId).assertEqual(22);
      expect(parsed[1].viewDate).assertEqual(500);
    });

    it('formatReadDateTime handles today, yesterday across month boundary, same year, prior year', 0, () => {
      setLocaleForTest('zh-CN');
      setHourCycleForTest(true);
      try {
        expect(formatReadDateTime(0, 1700000000)).assertEqual('');
        const now = Math.floor(new Date(2026, 2, 1, 10, 0, 0).getTime() / 1000);
        const today = Math.floor(new Date(2026, 2, 1, 8, 5, 0).getTime() / 1000);
        const yesterday = Math.floor(new Date(2026, 1, 28, 22, 21, 0).getTime() / 1000);
        const earlierYear = Math.floor(new Date(2026, 0, 15, 9, 30, 0).getTime() / 1000);
        const prevYear = Math.floor(new Date(2025, 11, 20, 14, 15, 0).getTime() / 1000);

        const todayText = formatReadDateTime(today, now);
        expect(todayText.includes('08:05')).assertTrue();
        const yestText = formatReadDateTime(yesterday, now);
        expect(yestText.includes('22:21')).assertTrue();
        const sameYearText = formatReadDateTime(earlierYear, now);
        expect(sameYearText.includes('09:30')).assertTrue();
        const prevYearText = formatReadDateTime(prevYear, now);
        expect(prevYearText.includes('2025')).assertTrue();
        expect(prevYearText.includes('14:15')).assertTrue();

        const infoRead: MessageReadInfo = { kind: 'read', readDate: today, viewers: [] };
        expect(readInfoMenuLabel(infoRead, now)).assertEqual(todayText);
      } finally {
        refreshLocale();
      }
    });

    it('incoming and local messages never issue requests', 0, () => {
      clearReadInfoCache();
      const bridge = new ReadInfoBridge();
      const client = makeClient(bridge);
      ensureReadInfo(client, 100, 1, false, (): void => {});
      ensureReadInfo(client, 100, 0, true, (): void => {});
      ensureReadInfo(client, 0, 5, true, (): void => {});
      expect(bridge.requests.length).assertEqual(0);
    });

    it('private chat caches terminal read date and skips duplicate fetches', 0, async () => {
      clearReadInfoCache();
      const bridge = new ReadInfoBridge();
      bridge.propsAnswer = { '@type': 'messageProperties', 'can_get_read_date': true };
      bridge.readDateAnswer = { '@type': 'messageReadDateRead', 'read_date': 1700001000 };
      const client = makeClient(bridge);
      let seenKind: string = '';
      ensureReadInfo(client, 10, 42, true, (info: MessageReadInfo): void => { seenKind = info.kind; });
      await settle();
      await settle();
      expect(seenKind).assertEqual('read');
      expect(readInfoCached(10, 42)?.readDate).assertEqual(1700001000);
      expect(bridge.requests.length).assertEqual(2);
      expect(bridge.requests[0]['@type']).assertEqual('getMessageProperties');
      expect(bridge.requests[1]['@type']).assertEqual('getMessageReadDate');

      ensureReadInfo(client, 10, 42, true, (): void => {});
      expect(bridge.requests.length).assertEqual(2);
    });

    it('unread status is not frozen so later open picks up read date', 0, async () => {
      clearReadInfoCache();
      const bridge = new ReadInfoBridge();
      bridge.propsAnswer = { '@type': 'messageProperties', 'can_get_read_date': true };
      bridge.readDateAnswer = { '@type': 'messageReadDateUnread' };
      const client = makeClient(bridge);
      ensureReadInfo(client, 10, 43, true, (): void => {});
      await settle();
      await settle();
      expect(readInfoCached(10, 43) === undefined).assertTrue();

      bridge.readDateAnswer = { '@type': 'messageReadDateRead', 'read_date': 1700002000 };
      let resolvedKind: string = '';
      ensureReadInfo(client, 10, 43, true, (info: MessageReadInfo): void => { resolvedKind = info.kind; });
      await settle();
      await settle();
      expect(resolvedKind).assertEqual('read');
      expect(readInfoCached(10, 43)?.readDate).assertEqual(1700002000);
    });

    it('small group fetches viewers sorted descending and caches interactive state', 0, async () => {
      clearReadInfoCache();
      const bridge = new ReadInfoBridge();
      bridge.propsAnswer = { '@type': 'messageProperties', 'can_get_viewers': true };
      const viewerList: TdObject[] = [
        { 'user_id': 2, 'view_date': 1700000200 } as TdObject,
        { 'user_id': 1, 'view_date': 1700000500 } as TdObject
      ];
      const viewersRes: TdObject = { '@type': 'messageViewers' };
      viewersRes['viewers'] = viewerList;
      bridge.viewersAnswer = viewersRes;
      const client = makeClient(bridge);
      let resolvedInfo: MessageReadInfo = { kind: 'none', readDate: 0, viewers: [] };
      ensureReadInfo(client, -100, 77, true, (info: MessageReadInfo): void => { resolvedInfo = info; });
      await settle();
      await settle();
      expect(resolvedInfo.kind).assertEqual('viewers');
      expect(resolvedInfo.viewers.length).assertEqual(2);
      expect(resolvedInfo.viewers[0].userId).assertEqual(1);
      expect(readInfoInteractive(resolvedInfo)).assertTrue();
      expect(readInfoDisplayVisible(resolvedInfo)).assertTrue();
    });

    it('clearReadInfoCache drops late in-flight responses and failed fetches do not poison cache', 0, async () => {
      clearReadInfoCache();
      const bridge = new ReadInfoBridge();
      bridge.hold = true;
      bridge.propsAnswer = { '@type': 'messageProperties', 'can_get_read_date': true };
      bridge.readDateAnswer = { '@type': 'messageReadDateRead', 'read_date': 1700003000 };
      const client = makeClient(bridge);
      let called: boolean = false;
      ensureReadInfo(client, 10, 50, true, (): void => { called = true; });
      clearReadInfoCache();
      bridge.deliverHeld();
      await settle();
      await settle();
      expect(called).assertFalse();
      expect(readInfoCached(10, 50) === undefined).assertTrue();

      bridge.failType = 'getMessageProperties';
      ensureReadInfo(client, 10, 51, true, (): void => { called = true; });
      await settle();
      expect(called).assertFalse();
      expect(readInfoCached(10, 51) === undefined).assertTrue();
    });
  });
}
