import { describe, it, expect } from '@ohos/hypium';
import { TdClient } from '../main/ets/tdkit/TdClient';
import { TdBridge, TdObject } from '../main/ets/tdkit/TdTypes';
import { GroupCallParticipantInfo } from '../main/ets/tdkit/GroupCallTypes';
import { GroupCallParticipantsStore } from '../main/ets/store/GroupCallParticipantsStore';

class FakeBridge implements TdBridge {
  onReceive: (json: string) => void = (): void => {};
  sent: string[] = [];
  init(cb: (json: string) => void): void { this.onReceive = cb; }
  send(json: string): void { this.sent.push(json); }
}

function makeParticipantUpdate(
  groupCallId: number,
  userId: number,
  order: string,
  endpointId: string,
  canUnmuteSelf: boolean = true,
  isHandRaised: boolean = false,
  volumeLevel: number = 10000,
  canBeMutedForAll: boolean = false,
  canBeUnmutedForAll: boolean = false
): TdObject {
  const sender: TdObject = { '@type': 'messageSenderUser', 'user_id': userId };
  const participant: TdObject = {
    '@type': 'groupCallParticipant',
    'participant_id': sender,
    'order': order,
    'is_current_user': false,
    'is_speaking': false,
    'is_muted_for_all_users': false,
    'is_muted_for_current_user': false,
    'audio_source_id': userId * 10,
    'can_unmute_self': canUnmuteSelf,
    'is_hand_raised': isHandRaised,
    'volume_level': volumeLevel,
    'can_be_muted_for_all_users': canBeMutedForAll,
    'can_be_unmuted_for_all_users': canBeUnmutedForAll
  };
  if (endpointId !== '') {
    const srcGroup: TdObject = { '@type': 'groupCallVideoSourceGroup', 'semantics': 'SIM', 'source_ids': [1, 2] };
    const videoInfo: TdObject = {
      '@type': 'groupCallParticipantVideoInfo',
      'endpoint_id': endpointId,
      'is_paused': false,
      'source_groups': [srcGroup]
    };
    participant['video_info'] = videoInfo;
  }
  return {
    '@type': 'updateGroupCallParticipant',
    'group_call_id': groupCallId,
    'participant': participant
  };
}

export default function groupCallParticipantsStoreTest() {
  describe('GroupCallParticipantsStore', () => {
    it('parses_extended_participant_fields', 0, () => {
      const b = new FakeBridge();
      const c = new TdClient(b);
      c.start();
      const store = new GroupCallParticipantsStore(c, 50);
      let latest: GroupCallParticipantInfo[] = [];
      store.subscribe((items: GroupCallParticipantInfo[]): void => {
        latest = items;
      });
      b.onReceive(JSON.stringify(makeParticipantUpdate(
        50, 1001, '999', 'ep1', false, true, 15000, true, true
      )));
      expect(latest.length).assertEqual(1);
      const p = latest[0];
      expect(p.canUnmuteSelf).assertEqual(false);
      expect(p.isHandRaised).assertEqual(true);
      expect(p.volumeLevel).assertEqual(15000);
      expect(p.canBeMutedForAllUsers).assertEqual(true);
      expect(p.canBeUnmutedForAllUsers).assertEqual(true);
      expect(p.videoSources.length).assertEqual(1);
      store.dispose();
    });

    it('clears_video_sources_immediately_on_empty_order_when_over_100', 0, () => {
      const b = new FakeBridge();
      const c = new TdClient(b);
      c.start();
      const store = new GroupCallParticipantsStore(c, 60);
      let latest: GroupCallParticipantInfo[] = [];
      store.subscribe((items: GroupCallParticipantInfo[]): void => {
        latest = items;
      });
      const callObj: TdObject = {
        '@type': 'groupCall',
        'id': 60,
        'participant_count': 120
      };
      b.onReceive(JSON.stringify({ '@type': 'updateGroupCall', 'group_call': callObj } as TdObject));
      b.onReceive(JSON.stringify(makeParticipantUpdate(60, 2001, '500', 'ep_2001')));
      expect(latest.length).assertEqual(1);
      expect(latest[0].videoSources.length).assertEqual(1);

      // Empty order signals removal even when reported count > 100.
      b.onReceive(JSON.stringify(makeParticipantUpdate(60, 2001, '', 'ep_2001')));
      expect(latest.length).assertEqual(1);
      expect(latest[0].videoSources.length).assertEqual(0);
      store.dispose();
    });
  });
}
