import { AlertDialog, PopoverDialog, PopoverOptions } from '@kit.ArkUI';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM } from '../../util/layoutBreakpoint';
import { shouldUsePopoverDialog } from '../../util/adaptiveSheet';

// 折叠屏 / 大屏跟手确认弹框组件（华为官方文档《双折叠应用开发》《三折叠应用开发》交互跟手规范）：
//   · 横向断点为 md / lg / xl（≥ 600vp）：使用 PopoverDialog 就近锚定触发控件弹出，缩短单手操作路径；
//   · 横向断点为 sm / xs（< 600vp）：使用标准居中 AlertDialog（CustomDialogController）。
@Component
export struct AdaptiveConfirmPopover {
  @StorageProp(KEY_WIDTH_BREAKPOINT) private widthBp: number = WIDTH_BP_SM;
  @Prop title: ResourceStr = '';
  @Prop message: ResourceStr = '';
  @Prop cancelText: ResourceStr = $r('app.string.cancel');
  @Prop confirmText: ResourceStr = $r('app.string.delete');
  @Prop destructive: boolean = false;
  @BuilderParam trigger: () => void = this.defaultTrigger;
  onConfirm: () => void = (): void => {};

  @State private popoverVisible: boolean = false;
  @State private popoverOpts: PopoverOptions = {
    builder: (): void => {
      this.popoverContent();
    },
    width: 300
  };
  private dialogController: CustomDialogController | null = null;

  @Builder
  private defaultTrigger(): void {
  }

  private openConfirm(): void {
    if (shouldUsePopoverDialog(this.widthBp)) {
      this.popoverVisible = true;
      return;
    }
    this.dialogController = new CustomDialogController({
      builder: AlertDialog({
        primaryTitle: this.title,
        content: this.message,
        primaryButton: {
          value: this.cancelText,
          action: (): void => {
            this.dialogController?.close();
          }
        },
        secondaryButton: {
          value: this.confirmText,
          role: this.destructive ? ButtonRole.ERROR : ButtonRole.NORMAL,
          action: (): void => {
            this.dialogController?.close();
            this.onConfirm();
          }
        }
      }),
      autoCancel: true
    });
    this.dialogController.open();
  }

  @Builder
  private popoverContent(): void {
    AlertDialog({
      primaryTitle: this.title,
      content: this.message,
      primaryButton: {
        value: this.cancelText,
        action: (): void => {
          this.popoverVisible = false;
        }
      },
      secondaryButton: {
        value: this.confirmText,
        role: this.destructive ? ButtonRole.ERROR : ButtonRole.NORMAL,
        action: (): void => {
          this.popoverVisible = false;
          this.onConfirm();
        }
      }
    });
  }

  @Builder
  private triggerAnchor(): void {
    Column() {
      this.trigger();
    }
    .onClick((): void => {
      this.openConfirm();
    });
  }

  build() {
    PopoverDialog({
      visible: this.popoverVisible,
      popover: this.popoverOpts,
      targetBuilder: (): void => {
        this.triggerAnchor();
      }
    });
  }
}
