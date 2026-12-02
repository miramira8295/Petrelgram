import { getChatStore, getFileService, getUserStore } from '../../tdkit/Globals';
import { GiveawayPeerInfo, watchGiveawayPeer } from '../../services/GiveawayPeerCache';
import { avatarInitialOf } from '../../util/avatarInitial';
import { subscribeAvatarFile } from '../../util/avatarFileChannel';
import { documentFileId, documentFilePath } from '../../util/drawnDocumentMedia';
import { clockTime, fullDateTime, monthDayTime } from '../../util/intlFormat';
import { ReactorRow } from '../../util/reactorGroups';
import { COLOR_BUBBLE_TEXT, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { AvatarView } from '../chatlist/AvatarView';

export const REACTOR_ROW_HEIGHT: number = 48;

function reactionTime(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds <= 0) { return ''; }
  const date = new Date(seconds * 1000);
  const now = new Date();
  if (date.getFullYear() !== now.getFullYear()) { return fullDateTime(date); }
  if (date.getMonth() === now.getMonth() && date.getDate() === now.getDate()) { return clockTime(date); }
  return monthDayTime(date);
}

@ComponentV2
export struct ReactorSenderRow {
  @Require @Param row: ReactorRow;
  @Local private name: string = '';
  @Local private avatarPath: string = '';
  @Computed private get timestamp(): string { return reactionTime(this.row.date ?? 0); }
  private offPeer: (() => void) | null = null;
  private offFile: (() => void) | null = null;

  private bindPhoto(id: number, knownPath: string): void {
    this.offFile?.();
    this.offFile = null;
    this.avatarPath = knownPath || (id > 0 ? getFileService().avatarPathOf(id) : '');
    if (id > 0 && this.avatarPath === '') {
      this.offFile = subscribeAvatarFile(id, (path: string): void => { this.avatarPath = path; });
      getFileService().prefetchAvatar(id);
    }
  }

  private detach(): void {
    this.offPeer?.();
    this.offFile?.();
    this.offPeer = null;
    this.offFile = null;
  }

  @Monitor('row')
  private bind(): void {
    this.detach();
    const user = this.row.userId > 0;
    const id = user ? this.row.userId : this.row.chatId;
    const users = getUserStore();
    const chat = user ? undefined : getChatStore().entryOf(id);
    const cachedName = user ? users.displayName(id) : chat?.title ?? '';
    const fileId = user ? users.photoFileId(id) : chat?.photoFileId ?? 0;
    this.name = cachedName || this.row.name;
    this.bindPhoto(fileId, chat?.avatarPath ?? '');
    if (id === 0 || (user && users.isDeleted(id)) || (cachedName !== '' && (fileId > 0 || chat !== undefined))) {
      return;
    }
    this.offPeer = watchGiveawayPeer(id, user, (peer: GiveawayPeerInfo | null): void => {
      if (peer === null) { return; }
      if (user && users.isDeleted(id)) {
        this.name = users.displayName(id);
        this.bindPhoto(0, '');
      } else {
        this.name = peer.name || this.name;
        this.bindPhoto(documentFileId(peer.photo), documentFilePath(peer.photo));
      }
    });
  }

  aboutToAppear(): void { this.bind(); }
  aboutToDisappear(): void { this.detach(); }

  build() {
    Row({ space: 10 }) {
      AvatarView({
        initials: avatarInitialOf(this.name), avatarPath: this.avatarPath,
        colorSeed: this.row.userId || this.row.chatId, avatarSize: 28
      });
      Column({ space: 1 }) {
        Text(this.name).fontSize(15).fontColor(COLOR_BUBBLE_TEXT)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        if (this.timestamp !== '') {
          Text(this.timestamp).fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1);
    }
    .width('100%').constraintSize({ minHeight: REACTOR_ROW_HEIGHT })
    .padding({ left: 14, right: 14, top: 4, bottom: 4 }).alignItems(VerticalAlign.Center);
  }
}
