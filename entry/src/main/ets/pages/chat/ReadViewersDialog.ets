import { ComponentContent, UIContext } from '@kit.ArkUI';
import { getFileService, getTdClient, getUserStore } from '../../tdkit/Globals';
import { GiveawayPeerInfo, watchGiveawayPeer } from '../../services/GiveawayPeerCache';
import { avatarInitialOf } from '../../util/avatarInitial';
import { subscribeAvatarFile } from '../../util/avatarFileChannel';
import { documentFileId, documentFilePath } from '../../util/drawnDocumentMedia';
import { logE } from '../../util/log';
import {
  MessageViewerEntry, fetchMessageViewers, formatReadDateTime
} from '../../util/messageReadInfo';
import { str } from '../../util/strings';
import {
  COLOR_ICON_SECONDARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import { AvatarView } from '../chatlist/AvatarView';

@ComponentV2
struct ReadViewerRow {
  @Require @Param viewer: MessageViewerEntry;
  @Param nowSec: number = 0;
  @Event onTap: () => void = (): void => {};

  @Local private name: string = '';
  @Local private avatarPath: string = '';
  private offPeer: (() => void) | null = null;
  private offFile: (() => void) | null = null;

  @Computed
  private get timestamp(): string {
    return formatReadDateTime(this.viewer.viewDate, this.nowSec);
  }

  private bindPhoto(fileId: number): void {
    this.offFile?.();
    this.offFile = null;
    this.avatarPath = fileId > 0 ? getFileService().avatarPathOf(fileId) : '';
    if (fileId > 0 && this.avatarPath === '') {
      this.offFile = subscribeAvatarFile(fileId, (path: string): void => {
        this.avatarPath = path;
      });
      getFileService().prefetchAvatar(fileId);
    }
  }

  private detach(): void {
    this.offPeer?.();
    this.offFile?.();
    this.offPeer = null;
    this.offFile = null;
  }

  @Monitor('viewer')
  private bind(): void {
    this.detach();
    const uid: number = this.viewer.userId;
    const users = getUserStore();
    const cachedName: string = users.displayName(uid);
    const fileId: number = users.photoFileId(uid);
    this.name = cachedName !== '' ? cachedName : str('cp_user_id', uid);
    this.bindPhoto(fileId);
    if (uid <= 0 || users.isDeleted(uid) || (cachedName !== '' && fileId > 0)) {
      return;
    }
    this.offPeer = watchGiveawayPeer(uid, true, (peer: GiveawayPeerInfo | null): void => {
      if (peer === null) {
        return;
      }
      if (users.isDeleted(uid)) {
        this.name = users.displayName(uid);
        this.bindPhoto(0);
      } else {
        this.name = peer.name || this.name;
        const peerFileId: number = documentFileId(peer.photo);
        const peerPath: string = documentFilePath(peer.photo);
        if (peerPath !== '') {
          this.avatarPath = peerPath;
        } else {
          this.bindPhoto(peerFileId);
        }
      }
    });
  }

  aboutToAppear(): void {
    this.bind();
  }

  aboutToDisappear(): void {
    this.detach();
  }

  build() {
    Row({ space: 12 }) {
      AvatarView({
        initials: avatarInitialOf(this.name),
        avatarPath: this.avatarPath,
        colorSeed: this.viewer.userId,
        avatarSize: 38
      });
      Column({ space: 2 }) {
        Text(this.name)
          .fontSize(15.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        if (this.timestamp !== '') {
          Text(this.timestamp)
            .fontSize(12.5)
            .fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
    }
    .width('100%')
    .constraintSize({ minHeight: 54 })
    .padding({ left: 16, right: 16, top: 7, bottom: 7 })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => { this.onTap(); });
  }
}

@ComponentV2
struct ReadViewersDialog {
  @Require @Param chatId: number;
  @Require @Param messageId: number;
  @Require @Param initialViewers: MessageViewerEntry[];
  @Param nowSec: number = 0;
  @Event onOpenUser: (userId: number) => void = (): void => {};
  @Event onClose: () => void = (): void => {};

  @Local private viewers: MessageViewerEntry[] = [];
  @Local private loadState: string = 'loading';
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.viewers = this.initialViewers.slice();
    this.loadState = this.viewers.length > 0 ? 'ready' : 'loading';
    const client = getTdClient();
    fetchMessageViewers(client, this.chatId, this.messageId).then((list: MessageViewerEntry[]): void => {
      if (!this.active || getTdClient() !== client) {
        return;
      }
      this.viewers = list;
      this.loadState = list.length > 0 ? 'ready' : 'empty';
    }).catch((e: Object): void => {
      if (!this.active || getTdClient() !== client) {
        return;
      }
      logE(`ReadViewersDialog fetch failed: ${e}`);
      this.loadState = this.viewers.length > 0 ? 'ready' : 'error';
    });
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  build() {
    Column({ space: 0 }) {
      Row({ space: 10 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(15)
            .fontColor([COLOR_ICON_SECONDARY]);
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(15)
            .fontColor([COLOR_ICON_SECONDARY])
            .margin({ left: -9 });
        }
        .alignItems(VerticalAlign.Center);

        Text(str('mb_read_by_title', this.viewers.length))
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });

        Row() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(16)
            .fontColor([COLOR_ICON_SECONDARY]);
        }
        .width(32)
        .height(32)
        .borderRadius(16)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .onClick((): void => { this.onClose(); });
      }
      .width('100%')
      .padding({ left: 16, right: 10, top: 14, bottom: 12 })
      .alignItems(VerticalAlign.Center);

      Divider().color($r('app.color.divider')).strokeWidth(0.6);

      if (this.viewers.length > 0) {
        Scroll() {
          Column({ space: 0 }) {
            ForEach(this.viewers, (viewer: MessageViewerEntry, idx: number): void => {
              if (idx > 0) {
                Divider().color($r('app.color.divider')).strokeWidth(0.5).margin({ left: 66, right: 16 });
              }
              ReadViewerRow({
                viewer: viewer,
                nowSec: this.nowSec,
                onTap: (): void => { this.onOpenUser(viewer.userId); }
              });
            }, (viewer: MessageViewerEntry): string => `${viewer.userId}:${viewer.viewDate}`);
          }
          .width('100%')
          .padding({ top: 4, bottom: 8 });
        }
        .width('100%')
        .constraintSize({ maxHeight: 360 })
        .scrollBar(BarState.Off);
      } else if (this.loadState === 'loading') {
        Row({ space: 10 }) {
          LoadingProgress().width(20).height(20).color(COLOR_ICON_SECONDARY);
          Text($r('app.string.chat_header_loading'))
            .fontSize(14)
            .fontColor(COLOR_TEXT_SECONDARY);
        }
        .width('100%')
        .height(92)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center);
      } else {
        Text(this.loadState === 'error'
          ? $r('app.string.mb_read_viewers_failed')
          : $r('app.string.mb_read_viewers_empty'))
          .fontSize(14)
          .fontColor(COLOR_TEXT_SECONDARY)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ left: 20, right: 20, top: 28, bottom: 28 });
      }
    }
    .width('86%')
    .constraintSize({ maxWidth: 360 })
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(20)
    .clip(true);
  }
}

interface ReadViewersDialogParams {
  chatId: number;
  messageId: number;
  initialViewers: MessageViewerEntry[];
  nowSec: number;
  onOpenUser: (userId: number) => void;
  onClose: () => void;
}

@Builder
function readViewersDialogLayer(p: ReadViewersDialogParams): void {
  ReadViewersDialog({
    chatId: p.chatId,
    messageId: p.messageId,
    initialViewers: p.initialViewers,
    nowSec: p.nowSec,
    onOpenUser: p.onOpenUser,
    onClose: p.onClose
  });
}

export function openReadViewersDialog(
  ui: UIContext,
  chatId: number,
  messageId: number,
  initialViewers: MessageViewerEntry[],
  onOpenUser: (userId: number) => void
): () => void {
  let content: ComponentContent<ReadViewersDialogParams> | null = null;
  const close = (): void => {
    const open: ComponentContent<ReadViewersDialogParams> | null = content;
    if (open === null) {
      return;
    }
    ui.getPromptAction().closeCustomDialog(open)
      .catch((e: Object): void => { logE(`openReadViewersDialog close failed: ${e}`); });
  };
  const params: ReadViewersDialogParams = {
    chatId,
    messageId,
    initialViewers,
    nowSec: Math.floor(Date.now() / 1000),
    onOpenUser: (userId: number): void => {
      close();
      onOpenUser(userId);
    },
    onClose: close
  };
  const node: ComponentContent<ReadViewersDialogParams> =
    new ComponentContent(ui, wrapBuilder(readViewersDialogLayer), params);
  content = node;
  ui.getPromptAction().openCustomDialog(node, {
    autoCancel: true,
    alignment: DialogAlignment.Center,
    onDidDisappear: (): void => {
      content = null;
      node.dispose();
    }
  }).catch((e: Object): void => {
    content = null;
    node.dispose();
    logE(`openReadViewersDialog open failed: ${e}`);
  });
  return close;
}
