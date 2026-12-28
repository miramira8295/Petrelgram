import { promptAction } from '@kit.ArkUI';
import { getActiveTdAccountSlot, getFolderStore, getTdClient } from '../../tdkit/Globals';
import { TdClient } from '../../tdkit/TdClient';
import { TdError } from '../../tdkit/TdTypes';
import { FolderInfo } from '../../store/FolderStore';
import { deleteFolder, FolderChatSummary, getFolderChatsToLeave, getFolderChatSummaries } from '../../store/FolderApi';
import { AvatarView } from '../chatlist/AvatarView';
import { containerBlur, overlayMaterial } from '../../util/overlayMaterial';
import { COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { plural, str } from '../../util/strings';
import { logE, logW } from '../../util/log';
import { showToast } from '../../util/toast';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM } from '../../util/layoutBreakpoint';
import { adaptiveSheetPreferType } from '../../util/adaptiveSheet';

const DANGER: string = '#E64646';

@Component
export struct FolderDeletePrompt {
  folderId: number = 0;
  title: string = '';
  folderSlot: string = '';
  onDone: () => void = (): void => {};
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp(KEY_WIDTH_BREAKPOINT) private widthBp: number = WIDTH_BP_SM;
  @State private sheetOpen: boolean = false;
  @State private busy: boolean = false;
  @State private leaveChoices: FolderChatSummary[] = [];
  @State private leaveSelected: number[] = [];
  private owner: TdClient | null = null;
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.owner = getTdClient();
    this.prepare();
  }

  aboutToDisappear(): void { this.active = false; }

  private finish(): void {
    if (!this.active) { return; }
    this.active = false;
    this.sheetOpen = false;
    this.onDone();
  }

  private valid(): boolean {
    return this.active && this.owner === getTdClient() && this.folderSlot === getActiveTdAccountSlot() &&
      getFolderStore().getFolders().some((folder: FolderInfo): boolean => folder.id === this.folderId);
  }

  private async prepare(): Promise<void> {
    if (!this.valid()) { this.finish(); return; }
    try {
      const ids = await getFolderChatsToLeave(this.folderId);
      if (!this.valid()) { this.finish(); return; }
      if (ids.length > 0) { this.leaveChoices = await getFolderChatSummaries(ids); }
    } catch (error) {
      // The user can still remove just the folder when optional suggestions are unavailable.
      logW('FolderDeletePrompt could not load optional chats');
    }
    if (!this.valid()) { this.finish(); return; }
    if (this.leaveChoices.length > 0) { this.sheetOpen = true; return; }
    this.getUIContext().getPromptAction().showDialog({
      title: $r('app.string.cf_delete'), message: str('cf_delete_confirm', this.title),
      buttons: [
        { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
        { text: $r('app.string.delete'), color: DANGER }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse): void => {
      if (result.index === 1) { this.remove([]); } else { this.finish(); }
    }).catch((): void => this.finish());
  }

  private setLeaving(id: number, checked: boolean): void {
    const present = this.leaveSelected.indexOf(id) >= 0;
    if (checked !== present) {
      this.leaveSelected = checked ? [...this.leaveSelected, id]
        : this.leaveSelected.filter((value: number): boolean => value !== id);
    }
  }

  private remove(ids: number[]): void {
    if (!this.valid()) { this.finish(); return; }
    if (this.busy) { return; }
    this.busy = true;
    deleteFolder(this.folderId, ids.slice()).then((): void => {
      if (this.active && this.owner === getTdClient()) { showToast($r('app.string.cf_deleted'), 1500); }
      this.finish();
    }).catch((error: TdError): void => {
      if (!this.valid()) { this.finish(); return; }
      this.busy = false;
      logE(`FolderDeletePrompt.delete failed: ${error.message}`);
      showToast($r('app.string.delete_failed_retry'), 1800);
      if (!this.sheetOpen) { this.finish(); }
    });
  }

  @Builder
  leaveSheet() {
    Column() {
      Text($r('app.string.cf_delete')).fontSize(19).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
        .padding({ top: 14, bottom: 4 });
      Text(str('cf_delete_note', this.title))
        .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center)
        .padding({ left: 24, right: 24, bottom: 8 });
      List() {
        ForEach(this.leaveChoices, (chat: FolderChatSummary) => {
          ListItem() {
            Row({ space: 12 }) {
              AvatarView({ avatarPath: chat.avatarPath, initials: chat.initials, colorSeed: chat.id, avatarSize: 38 });
              Text(chat.title).fontSize(16).fontColor(COLOR_TEXT_PRIMARY).layoutWeight(1)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
              Toggle({ type: ToggleType.Checkbox, isOn: this.leaveSelected.indexOf(chat.id) >= 0 })
                .selectedColor(DANGER).enabled(!this.busy).onChange((checked: boolean): void => this.setLeaving(chat.id, checked));
            }.width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 });
          }
        }, (chat: FolderChatSummary): string => `leave_${chat.id}`);
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off);
      Text(this.leaveSelected.length > 0 ? plural('cf_delete_and_leave', this.leaveSelected.length, this.leaveSelected.length) : $r('app.string.cf_delete_only'))
        .fontSize(16).fontWeight(FontWeight.Medium).fontColor(Color.White).textAlign(TextAlign.Center)
        // width('100%') 不能和横向 margin 同时用：百分比宽先按父宽定值，margin 再叠在
        // 外部，总宽 = 父宽 + left + right，右端会被裁掉。宽度改用 calc 扣掉左右 margin。
        .width('calc(100% - 32vp)').padding({ top: 12, bottom: 12 }).backgroundColor(DANGER).borderRadius(12)
        .margin({ left: 16, right: 16, top: 8, bottom: this.bottomSafe + 10 })
        .enabled(!this.busy).onClick((): void => this.remove(this.leaveSelected));
    }.width('100%').height('100%');
  }

  build() {
    Blank().width(0).height(0).bindSheet($$this.sheetOpen, this.leaveSheet(), {
      height: '72%', preferType: adaptiveSheetPreferType(this.widthBp), enableHoverMode: true,
      backgroundColor: COLOR_SURFACE, dragBar: true,
      blurStyle: containerBlur('dialog'), systemMaterial: overlayMaterial('dialog'),
      onDisappear: (): void => this.finish()
    });
  }
}
