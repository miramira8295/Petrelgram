import { showToast } from '../../util/toast';
import { collapseFloatingVideo } from '../../util/floatingVideoRuntime';
import { getActiveTdAccountSlot, getChatStore, getTdClient } from '../../tdkit/Globals';
import { hideNoticeListScope, showNoticeListScope } from '../../util/notificationPresence';
import { toggleGeneralForumTopicHidden } from '../../store/ChatAdminApi';
import { canCreateForumTopic, permissionsFromTd } from '../../util/chatPermissions';
import { TdObject, TdRequest, TdError } from '../../tdkit/TdTypes';
import { ForumTopicRow as TopicRow } from '../../util/forumTopicModel';
import { ForumTopicsStore } from '../../store/ForumTopicsStore';
import {
  COLOR_PAGE_BG, COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { logE } from '../../util/log';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import { CHAT_LIST_NOW } from '../chatlist/ChatListFreeze';
import { ForumSplitTopicRow, forumTopicRowKey } from '../chatlist/ForumSplitView';

// 行 key 带上所有显示用到的字段：LazyForEach 只在 key 变了时重建那一行。
function topicRowKey(row: TopicRow): string {
  return forumTopicRowKey(row);
}

// 路由表（router_map.json）的 buildFunction 指向这里。系统在跳转时动态加载
// 本模块并调用它，页面因此不再需要进 main_pages.json。
@Builder
export function ForumTopicsPageBuilder(): void {
  ForumTopicsPage();
}

// 话题群（forum）的话题列表页。点话题 → ChatPage(threadRootId)。
@Component
export struct ForumTopicsPage {
  // 本页所在的 Navigation 栈，onReady 时拿到。返回按钮靠它出栈——本页已不是
  // router 页，this.getUIContext().getRouter().back() 弹不到自己。
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  // 路由参数。router 时代靠 this.getUIContext().getRouter().getParams() 现取，NavDestination 要在
  // onReady 里从 NavDestinationContext 拿，而 onReady 实测晚于 aboutToAppear
  // （平板 API 26，见 ChatPage 的同名注释），所以吃参数的那一段整体挪进了
  // applyRouteParams()。
  private navParams: Record<string, Object> | undefined = undefined;
  // applyRouteParams() 的一次性守卫：那段里 push 了两个 TDLib 订阅，重入会把
  // 同一个订阅叠两份，而 aboutToDisappear 只退订它当时看到的那一份。
  private paramsApplied: boolean = false;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp(CHAT_LIST_NOW) nowSec: number = Math.floor(Date.now() / 1000);
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @State title: string = str('ft_topics');
  @State @Watch('syncRowsData') rows: TopicRow[] = [];
  @State loadState: string = 'loading'; // loading | ready | error
  @State creating: boolean = false;
  @State private canManageTopics: boolean = false;
  @State private canCreateTopics: boolean = false;
  private chatId: number = 0;
  private active: boolean = false;

  private topicsStore: ForumTopicsStore = new ForumTopicsStore(getTdClient());
  private unsubTopics: (() => void) | null = null;
  // 话题列表的 LazyForEach 数据源（见 syncRowsData）。
  private rowsData: KeyedListDataSource<TopicRow> = new KeyedListDataSource<TopicRow>('forum-topics');

  aboutToAppear(): void {
    // 留在这里的只有这一行：它与路由参数无关，且必须早于任何 load() 的回调
    // 落地（topicsStore 订阅回调都用 this.active 判断本页是否还在）。
    this.active = true;
    // 下面原本还有一段（读 params → 定 chatId/title → 两个 TDLib 订阅 → load()）。
    // 实测 onReady 晚于 aboutToAppear，在这里读 navParams 只会读到 undefined、
    // chatId 落成 0、页面静默停在 error 态，所以那段整体搬进了 applyRouteParams()。
  }

  // 路由参数就绪后的初始化。委托 ForumTopicsStore 统一管理列表拉取、已读水位同步与实时更新。
  private applyRouteParams(): void {
    if (this.paramsApplied) {
      return;
    }
    this.paramsApplied = true;
    const params = this.navParams;
    this.chatId = params !== undefined ? ((params['chatId'] as number | undefined) ?? 0) : 0;
    const title = params !== undefined ? ((params['title'] as string | undefined) ?? '') : '';
    if (title !== '') {
      this.title = title;
    }
    this.unsubTopics = this.topicsStore.subscribe((): void => {
      if (!this.active) {
        return;
      }
      this.rows = this.topicsStore.getRows();
      this.loadState = this.topicsStore.getState();
    });
    this.topicsStore.open(this.chatId);
    this.refreshTopicRights();
  }

  private refreshTopicRights(): void {
    if (this.chatId === 0) {
      this.canManageTopics = false;
      this.canCreateTopics = false;
      return;
    }
    this.canManageTopics = getChatStore().canManageTopics(this.chatId);
    const req: TdRequest = { '@type': 'getChat' };
    req['chat_id'] = this.chatId;
    const reqChatId: number = this.chatId;
    getTdClient().send(req, 10000).then((chat: TdObject): void => {
      if (!this.active || reqChatId !== this.chatId) { return; }
      this.canManageTopics = getChatStore().canManageTopics(this.chatId);
      const perms = permissionsFromTd(chat['permissions'] as TdObject | undefined);
      const status = getChatStore().viewerStatusOf(this.chatId);
      this.canCreateTopics = this.canManageTopics || canCreateForumTopic(status, perms);
    }).catch((): void => {});
  }

  // 返回上一层。**不能用 this.getUIContext().getRouter().back()**：本页是 HdsNavDestination，router 页栈里
  // 只剩 Index 一层，this.getUIContext().getRouter().back() 弹掉的是 Index——平板模拟器实测（Task 7 修复轮 1）
  // 的现象是「点返回箭头直接退到桌面」。要出的是 Navigation 栈。
  private goBack(): void {
    const stack = this.navStack;
    if (stack === undefined) {
      // navStack 由 onReady(ctx.pathStack) 填，而 onReady 必先于本页可见，所以
      // 这一支不该发生。这里**故意不回退到 this.getUIContext().getRouter().back()**：那正是会退出应用的
      // 那条路，把返回键做成"什么都不做 + 一条日志"远比把应用关掉好。
      logE('ForumTopicsPage.goBack: navStack missing, back ignored');
      return;
    }
    // pop() 弹的就是本页这一层。栈空时它返回 undefined，但那意味着"本页正显示
    // 却不在栈里"，不可能发生，故不另做处理。
    stack.pop();
  }

  aboutToDisappear(): void {
    markChatDestHidden(this.chatDestToken, true);
    hideNoticeListScope(this.chatDestToken);
    this.active = false;
    this.unsubTopics?.();
    this.unsubTopics = null;
    this.topicsStore.close();
  }

  // 迁移前是 onPageShow，改由 HdsNavDestination.onShown() 触发。
  private handleShown(): void {
    if (this.chatId !== 0) {
      showNoticeListScope(this.chatDestToken, getActiveTdAccountSlot(), this.chatId, 'forumList');
    }
    // 从话题内返回时刷新未读数/最后消息与创建权限。
    this.refreshTopicRights();
    if (this.loadState === 'ready') {
      this.topicsStore.reload();
    }
  }

  private load(): void {
    if (this.chatId === 0) {
      this.loadState = 'error';
      return;
    }
    this.topicsStore.reload();
  }

  // --- 话题管理（长按菜单） ---

  private topicRequest(type: string, topicId: number): TdRequest {
    const req: TdRequest = { '@type': type };
    req['chat_id'] = this.chatId;
    req['forum_topic_id'] = topicId;
    return req;
  }

  private manageFailed(action: string, e: TdError): void {
    logE(`ForumTopicsPage.${action} failed: ${e.message}`);
    showToast(str('ft_action_failed', action === 'delete' ? str('delete') : str('ft_action_word')), 2000);
  }

  private togglePinned(row: TopicRow): void {
    const req = this.topicRequest('toggleForumTopicIsPinned', row.threadId);
    req['is_pinned'] = !row.isPinned;
    getTdClient().send(req).catch((e: TdError): void => this.manageFailed('pin', e));
  }

  private toggleClosed(row: TopicRow): void {
    const req = this.topicRequest('toggleForumTopicIsClosed', row.threadId);
    req['is_closed'] = !row.isClosed;
    getTdClient().send(req).catch((e: TdError): void => this.manageFailed('close', e));
  }

  private renameTopic(row: TopicRow, name: string): void {
    if (name.trim() === '' || name.trim() === row.name) {
      return;
    }
    const req = this.topicRequest('editForumTopic', row.threadId);
    req['name'] = name.trim();
    req['edit_icon_custom_emoji'] = false;
    getTdClient().send(req).catch((e: TdError): void => this.manageFailed('rename', e));
  }

  private toggleHiddenGeneral(row: TopicRow): void {
    const nextHidden: boolean = !(row.isHidden ?? false);
    toggleGeneralForumTopicHidden(this.chatId, nextHidden)
      .then((): void => {
        if (this.active) { this.topicsStore.reload(); }
      })
      .catch((e: TdError): void => this.manageFailed('hide', e));
  }

  private confirmDelete(row: TopicRow): void {
    this.getUIContext().getPromptAction().showDialog({
      title: $r('app.string.ft_delete_topic'),
      message: str('ft_delete_confirm', row.name),
      buttons: [
        { text: $r('app.string.cancel'), color: '#8E8E93' },
        { text: $r('app.string.delete'), color: '#E5484D' }
      ]
    }).then((result): void => {
      if (result.index !== 1) {
        return;
      }
      getTdClient().send(this.topicRequest('deleteForumTopic', row.threadId))
        .then((): void => {
          this.topicsStore.reload();
        })
        .catch((e: TdError): void => this.manageFailed('delete', e));
    }).catch((): void => {});
  }

  private showTopicMenu(row: TopicRow): void {
    if (!this.canManageTopics) {
      return;
    }
    if (row.isGeneral) {
      // A3: General 话题支持置顶与隐藏/显示（不可删除或重命名）。
      this.getUIContext().getPromptAction().showActionMenu({
        title: row.name,
        buttons: [
          { text: row.isPinned ? $r('app.string.ft_unpin') : $r('app.string.ft_pin'), color: '#007AFF' },
          { text: (row.isHidden ?? false) ? $r('app.string.ft_show_general') : $r('app.string.ft_hide_general'), color: '#007AFF' }
        ]
      }).then((result): void => {
        if (result.index === 0) {
          this.togglePinned(row);
        } else if (result.index === 1) {
          this.toggleHiddenGeneral(row);
        }
      }).catch((): void => {});
      return;
    }
    this.getUIContext().getPromptAction().showActionMenu({
      title: row.name,
      buttons: [
        { text: row.isPinned ? $r('app.string.ft_unpin') : $r('app.string.ft_pin'), color: '#007AFF' },
        { text: row.isClosed ? $r('app.string.ft_reopen') : $r('app.string.ft_close_topic'), color: '#007AFF' },
        { text: $r('app.string.ft_rename'), color: '#007AFF' },
        { text: $r('app.string.ft_delete_topic'), color: '#E5484D' }
      ]
    }).then((result): void => {
      if (result.index === 0) {
        this.togglePinned(row);
      } else if (result.index === 1) {
        this.toggleClosed(row);
      } else if (result.index === 2) {
        this.renameTarget = row;
        this.pendingTopicName = row.name;
        this.showNameInput = true;
      } else if (result.index === 3) {
        this.confirmDelete(row);
      }
    }).catch((): void => {});
  }

  private renameTarget: TopicRow | null = null;

  private openTopic(row: TopicRow): void {
    const params: Record<string, Object> = {
      'chatId': this.chatId,
      'forumTopicId': row.threadId,
      'topicName': row.name
    };
    navigateToChat(params, 'content').catch(logChatNavFailure);
  }

  // 话题列表变了（加载、未读 / 最后一条更新、改名、删除）：交给 LazyForEach。
  private syncRowsData(): void {
    this.rowsData.update(this.rows,
      this.rows.map((row: TopicRow): string => `${row.threadId}`),
      this.rows.map((row: TopicRow): string => topicRowKey(row)));
  }

  private createTopic(name: string): void {
    if (this.creating || name.trim() === '') {
      return;
    }
    this.creating = true;
    const reqChatId: number = this.chatId;
    const req: TdRequest = { '@type': 'createForumTopic' };
    req['chat_id'] = reqChatId;
    req['name'] = name.trim();
    getTdClient().send(req).then((info: TdObject): void => {
      if (!this.active || reqChatId !== this.chatId) {
        return;
      }
      this.creating = false;
      const threadId: number = (info['forum_topic_id'] as number | undefined) ?? 0;
      if (threadId > 0) {
        this.load();
        this.openTopic({
          threadId: threadId, name: name.trim(), iconColor: '#6FB9F0',
          isGeneral: false, isClosed: false, isPinned: false,
          unreadCount: 0, lastMessageText: ''
        });
      }
    }).catch((e: TdError): void => {
      if (!this.active || reqChatId !== this.chatId) {
        return;
      }
      this.creating = false;
      logE(`ForumTopicsPage.createForumTopic failed: ${e.message}`);
      showToast($r('app.string.ft_create_failed'), 2000);
    });
  }

  @State showNameInput: boolean = false;
  @State pendingTopicName: string = '';

  build() {
    HdsNavDestination() {
    Column() {
      Row({ space: 6 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(25).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .onClick((): void => this.goBack());
        Column({ space: 1 }) {
          Text(this.title).fontSize(19).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          Text(plural('ft_topic_count', this.rows.length, this.rows.length)).fontSize(11).fontColor(COLOR_TEXT_SECONDARY);
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1);
        if (this.canCreateTopics || this.canManageTopics) {
          Row() {
            SymbolGlyph($r('sys.symbol.plus')).fontSize(22).fontColor([COLOR_TEXT_PRIMARY]);
          }
          .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
          .onClick((): void => {
            this.renameTarget = null;
            this.pendingTopicName = '';
            this.showNameInput = true;
          });
        }
      }
      .width('100%').padding({ left: 8, right: 8, top: this.topSafe + 6, bottom: 6 });
      if (this.loadState === 'loading') {
        Column() {
          LoadingProgress().width(34).height(34);
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center);
      } else if (this.loadState === 'error') {
        Column({ space: 10 }) {
          Text($r('app.string.ft_load_failed')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
          Button($r('app.string.settings_retry')).onClick((): void => {
            this.loadState = 'loading';
            this.load();
          });
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center);
      } else {
        List() {
          // LazyForEach + 复用行（ForumSplitTopicRow）：大话题群有上百个话题，原来 ForEach 一次全建。
          // 点击和长按挂在 ListItem 上，闭包随行 key 重建。
          LazyForEach(this.rowsData, (row: TopicRow) => {
            ListItem() {
              ForumSplitTopicRow({
                name: row.name,
                iconColor: row.iconColor,
                iconCustomEmojiPath: row.iconCustomEmojiPath ?? '',
                iconEmoji: row.iconEmoji ?? '',
                isGeneral: row.isGeneral,
                isClosed: row.isClosed,
                isPinned: row.isPinned,
                unreadCount: row.unreadCount,
                lastMessageText: row.lastMessageText,
                lastMessageDate: row.lastMessageDate ?? 0,
                lastMessageSendState: row.lastMessageSendState ?? 'none',
                lastSenderName: row.lastSenderName ?? '',
                lastMessageThumb: row.lastMessageThumb ?? '',
                topicMuted: row.isMuted ?? false,
                nowSec: this.nowSec
              });
            }
            .onClick((): void => this.openTopic(row))
            .gesture(LongPressGesture({ fingers: 1, repeat: false })
              .onAction((): void => this.showTopicMenu(row)));
          }, (row: TopicRow, index: number): string =>
            guardKey(this.rowsData.keyTableId, index, topicRowKey(row)));
        }
        .width('100%').layoutWeight(1).cachedCount(4)
        .backgroundColor(COLOR_SURFACE)
        .padding({ bottom: this.bottomSafe + 12 });
      }
      if (this.showNameInput) {
        Column({ space: 10 }) {
          Text(this.renameTarget !== null ? $r('app.string.ft_rename_topic') : $r('app.string.ft_new_topic'))
            .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
          TextInput({ placeholder: $r('app.string.ft_topic_name'), text: this.pendingTopicName })
            .fontSize(15).height(42).maxLength(128)
            .onChange((value: string): void => {
              this.pendingTopicName = value;
            });
          Row({ space: 12 }) {
            Button($r('app.string.cancel')).buttonStyle(ButtonStyleMode.NORMAL).layoutWeight(1)
              .onClick((): void => {
                this.showNameInput = false;
                this.pendingTopicName = '';
                this.renameTarget = null;
              });
            Button(this.renameTarget !== null ? $r('app.string.save') : (this.creating ? $r('app.string.creating_dots') : $r('app.string.create')))
              .backgroundColor(COLOR_PRIMARY).layoutWeight(1)
              .enabled(!this.creating && this.pendingTopicName.trim() !== '')
              .onClick((): void => {
                const name: string = this.pendingTopicName;
                const target: TopicRow | null = this.renameTarget;
                this.showNameInput = false;
                this.pendingTopicName = '';
                this.renameTarget = null;
                if (target !== null) {
                  this.renameTopic(target, name);
                } else {
                  this.createTopic(name);
                }
              });
          }
          .width('100%');
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: this.bottomSafe + 16 })
        .backgroundColor(COLOR_SURFACE)
        .borderRadius({ topLeft: 16, topRight: 16 });
      }
    }
    .width('100%').height('100%').backgroundColor(COLOR_PAGE_BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
    }
    // 本页自绘标题栏（返回键 + 群名 + 话题数那一条），不要 HDS 的。
    .hideTitleBar(true)
    .onBackPressed((): boolean => collapseFloatingVideo())
    .onReady((ctx: NavDestinationContext): void => {
      this.navStack = ctx.pathStack;
      this.navParams = ctx.pathInfo.param as Record<string, Object> | undefined;
      // 必须在这里调而不是等 aboutToAppear：实测 onReady 晚于 aboutToAppear。
      this.applyRouteParams();
    })
    .onWillShow((): void => { markChatDestShown(this.chatDestToken); })
    .onShown((): void => {
      markChatDestShown(this.chatDestToken);
      this.handleShown();
    })
    .onHidden((): void => {
      markChatDestHidden(this.chatDestToken);
      hideNoticeListScope(this.chatDestToken);
    })
    .width('100%').height('100%');
  }
}
