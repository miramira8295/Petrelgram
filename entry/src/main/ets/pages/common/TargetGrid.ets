import { ShareRow } from '../../util/shareSearch';
import { KeyedListDataSource } from './KeyedListDataSource';
import { TargetAvatarCell } from './TargetAvatarCell';
import { forwardColumnsTemplate, forwardGridColumns } from '../../util/forwardFolders';

function sameRowDisplay(a: ShareRow, b: ShareRow): boolean {
  return a.title === b.title && a.avatarPath === b.avatarPath &&
    a.initials === b.initials && a.isSavedMessages === b.isSavedMessages;
}

@Observed
export class TargetRowState {
  readonly id: number;
  row: ShareRow;
  selected: boolean;
  busy: boolean;

  constructor(row: ShareRow, selected: boolean = false, busy: boolean = false) {
    this.id = row.chatId;
    this.row = row;
    this.selected = selected;
    this.busy = busy;
  }

  update(row: ShareRow, selected: boolean, busy: boolean): void {
    if (!sameRowDisplay(this.row, row)) {
      this.row = row;
    }
    this.updateStatus(selected, busy);
  }

  updateStatus(selected: boolean, busy: boolean): void {
    if (this.selected !== selected) {
      this.selected = selected;
    }
    if (this.busy !== busy) {
      this.busy = busy;
    }
  }
}

// 转发 / 分享网格的零拷贝数据模型：
// - 由父面板持有稳定引用，不再经 V1 @Prop 深拷贝整份 ShareRow[]；
// - setSelection 只精准修改增删与 busy 变化的个别 TargetRowState（O(Δ)），
//   绝不遍历整表，也绝不重建 LazyForEach 数据集。
export class TargetGridModel {
  readonly data: KeyedListDataSource<TargetRowState> = new KeyedListDataSource<TargetRowState>('target-grid');
  private states: Map<number, TargetRowState> = new Map<number, TargetRowState>();
  private selected: Set<number> = new Set<number>();
  private busyId: number = 0;

  setRows(rows: ShareRow[]): void {
    const next: TargetRowState[] = [];
    const ids: string[] = [];
    const live: Set<number> = new Set<number>();
    for (let i: number = 0; i < rows.length; i++) {
      const row: ShareRow = rows[i];
      if (live.has(row.chatId)) { continue; }
      live.add(row.chatId);
      const isSelected: boolean = this.selected.has(row.chatId);
      const isBusy: boolean = this.busyId === row.chatId;
      let state: TargetRowState | undefined = this.states.get(row.chatId);
      if (state === undefined) {
        state = new TargetRowState(row, isSelected, isBusy);
        this.states.set(row.chatId, state);
      } else {
        state.update(row, isSelected, isBusy);
      }
      next.push(state);
      ids.push(`${state.id}`);
    }
    this.states.forEach((_state: TargetRowState, id: number): void => {
      if (!live.has(id)) { this.states.delete(id); }
    });
    this.data.update(next, ids, ids);
  }

  setSelection(selectedIds: number[], busyId: number): void {
    const nextSelected: Set<number> = new Set<number>(selectedIds);
    const prevSelected: Set<number> = this.selected;
    const prevBusy: number = this.busyId;
    this.selected = nextSelected;
    this.busyId = busyId;

    prevSelected.forEach((id: number): void => {
      if (!nextSelected.has(id)) {
        this.states.get(id)?.updateStatus(false, busyId === id);
      }
    });
    nextSelected.forEach((id: number): void => {
      if (!prevSelected.has(id)) {
        this.states.get(id)?.updateStatus(true, busyId === id);
      }
    });
    if (prevBusy !== busyId) {
      if (prevBusy !== 0) {
        this.states.get(prevBusy)?.updateStatus(nextSelected.has(prevBusy), false);
      }
      if (busyId !== 0) {
        this.states.get(busyId)?.updateStatus(nextSelected.has(busyId), true);
      }
    }
  }

  stateOf(chatId: number): TargetRowState | undefined {
    return this.states.get(chatId);
  }

  count(): number {
    return this.data.totalCount();
  }
}

@Reusable
@Component
struct TargetRowCell {
  @ObjectLink target: TargetRowState;
  onToggle: (id: number) => void = (): void => {};

  aboutToReuse(params: Record<string, Object>): void {
    const handler = params['onToggle'];
    if (typeof handler === 'function') {
      this.onToggle = handler as (id: number) => void;
    }
  }

  build() {
    TargetAvatarCell({
      avatarPath: this.target.row.avatarPath,
      initials: this.target.row.initials,
      colorSeed: this.target.id,
      savedMessages: this.target.row.isSavedMessages,
      title: this.target.row.title,
      selected: this.target.selected,
      busy: this.target.busy
    })
      .onClick((): void => { this.onToggle(this.target.id); });
  }
}

@Component
export struct TargetRecentCell {
  @ObjectLink target: TargetRowState;
  @Prop avatarSize: number = 50;
  @Prop cellWidth: number = 70;
  onToggle: (id: number) => void = (): void => {};

  build() {
    TargetAvatarCell({
      avatarPath: this.target.row.avatarPath,
      initials: this.target.row.initials,
      colorSeed: this.target.id,
      savedMessages: this.target.row.isSavedMessages,
      title: this.target.row.title,
      selected: this.target.selected,
      busy: this.target.busy,
      avatarSize: this.avatarSize,
      titleLines: 1
    })
      .width(this.cellWidth)
      .onClick((): void => { this.onToggle(this.target.id); });
  }
}

@Component
export struct TargetGrid {
  model: TargetGridModel = new TargetGridModel();
  @StorageProp('screenWidthVp') screenW: number = 360;
  onToggle: (id: number) => void = (): void => {};
  onMore: () => void = (): void => {};

  private readonly handleToggle: (id: number) => void = (id: number): void => {
    this.onToggle(id);
  };

  build() {
    Grid() {
      LazyForEach(this.model.data, (item: TargetRowState): void => {
        GridItem() {
          TargetRowCell({ target: item, onToggle: this.handleToggle })
            .reuseId('target_cell');
        }
      }, (item: TargetRowState): string => `${item.id}`);
    }
    .columnsTemplate(forwardColumnsTemplate(forwardGridColumns(this.screenW - 40)))
    .rowsGap(4).columnsGap(4).width('100%').height('100%')
    .cachedCount(2).scrollBar(BarState.Auto).onReachEnd((): void => { this.onMore(); });
  }
}
