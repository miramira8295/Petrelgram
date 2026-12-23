import { ShareRow } from '../../util/shareSearch';
import { KeyedListDataSource } from './KeyedListDataSource';
import { TargetAvatarCell } from './TargetAvatarCell';
import { forwardColumnsTemplate, forwardGridColumns } from '../../util/forwardFolders';
import { forwardSheetGridColumns } from '../../util/forwardTargetModel';

function sameRowDisplay(a: ShareRow, b: ShareRow): boolean {
  return a.title === b.title && a.avatarPath === b.avatarPath &&
    a.initials === b.initials && a.isSavedMessages === b.isSavedMessages;
}

@Observed
export class TargetRowState {
  readonly id: number;
  row: ShareRow;
  selected: boolean;
  selectedCount: number;
  badgeKind: string;
  busy: boolean;

  constructor(row: ShareRow, selected: boolean = false, busy: boolean = false,
    selectedCount: number = 0, badgeKind: string = '') {
    this.id = row.chatId;
    this.row = row;
    this.selected = selected;
    this.selectedCount = selectedCount;
    this.badgeKind = badgeKind;
    this.busy = busy;
  }

  update(row: ShareRow, selected: boolean, busy: boolean,
    selectedCount: number = selected ? 1 : 0, badgeKind?: string): void {
    if (!sameRowDisplay(this.row, row)) {
      this.row = row;
    }
    this.updateStatus(selected, busy, selectedCount);
    if (badgeKind !== undefined && this.badgeKind !== badgeKind) {
      this.badgeKind = badgeKind;
    }
  }

  updateStatus(selected: boolean, busy: boolean, selectedCount: number = selected ? 1 : 0): void {
    if (this.selected !== selected) {
      this.selected = selected;
    }
    if (this.selectedCount !== selectedCount) {
      this.selectedCount = selectedCount;
    }
    if (this.busy !== busy) {
      this.busy = busy;
    }
  }

  updateBadgeKind(badgeKind: string): void {
    if (this.badgeKind !== badgeKind) {
      this.badgeKind = badgeKind;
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
  private selectedCounts: Map<number, number> = new Map<number, number>();
  private badgeKinds: Map<number, string> = new Map<number, string>();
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
      const selCount: number = this.selectedCounts.get(row.chatId) ?? (isSelected ? 1 : 0);
      const badge: string = this.badgeKinds.get(row.chatId) ?? '';
      const isBusy: boolean = this.busyId === row.chatId;
      let state: TargetRowState | undefined = this.states.get(row.chatId);
      if (state === undefined) {
        state = new TargetRowState(row, isSelected, isBusy, selCount, badge);
        this.states.set(row.chatId, state);
      } else {
        state.update(row, isSelected, isBusy, selCount, badge);
      }
      next.push(state);
      ids.push(`${state.id}`);
    }
    this.states.forEach((_state: TargetRowState, id: number): void => {
      if (!live.has(id)) { this.states.delete(id); }
    });
    this.data.update(next, ids, ids);
  }

  setBadgeKind(chatId: number, badgeKind: string): void {
    if (badgeKind === '') {
      this.badgeKinds.delete(chatId);
    } else {
      this.badgeKinds.set(chatId, badgeKind);
    }
    this.states.get(chatId)?.updateBadgeKind(badgeKind);
  }

  setSelectionCounts(counts: Map<number, number>, busyId: number): void {
    const prevCounts: Map<number, number> = this.selectedCounts;
    const prevBusy: number = this.busyId;
    const nextSelected: Set<number> = new Set<number>();
    const nextCounts: Map<number, number> = new Map<number, number>();
    counts.forEach((cnt: number, id: number): void => {
      if (cnt > 0) {
        nextSelected.add(id);
        nextCounts.set(id, cnt);
      }
    });
    this.selected = nextSelected;
    this.selectedCounts = nextCounts;
    this.busyId = busyId;

    prevCounts.forEach((_cnt: number, id: number): void => {
      if (!nextCounts.has(id)) {
        this.states.get(id)?.updateStatus(false, busyId === id, 0);
      }
    });
    nextCounts.forEach((cnt: number, id: number): void => {
      if ((prevCounts.get(id) ?? 0) !== cnt) {
        this.states.get(id)?.updateStatus(true, busyId === id, cnt);
      }
    });
    if (prevBusy !== busyId) {
      if (prevBusy !== 0) {
        const c: number = nextCounts.get(prevBusy) ?? 0;
        this.states.get(prevBusy)?.updateStatus(c > 0, false, c);
      }
      if (busyId !== 0) {
        const c: number = nextCounts.get(busyId) ?? 0;
        this.states.get(busyId)?.updateStatus(c > 0, true, c);
      }
    }
  }

  setSelection(selectedIds: number[], busyId: number): void {
    const nextSelected: Set<number> = new Set<number>(selectedIds);
    const prevSelected: Set<number> = this.selected;
    const prevBusy: number = this.busyId;
    this.selected = nextSelected;
    this.selectedCounts.clear();
    nextSelected.forEach((id: number): void => { this.selectedCounts.set(id, 1); });
    this.busyId = busyId;

    prevSelected.forEach((id: number): void => {
      if (!nextSelected.has(id)) {
        this.states.get(id)?.updateStatus(false, busyId === id, 0);
      }
    });
    nextSelected.forEach((id: number): void => {
      if (!prevSelected.has(id)) {
        this.states.get(id)?.updateStatus(true, busyId === id, 1);
      }
    });
    if (prevBusy !== busyId) {
      if (prevBusy !== 0) {
        this.states.get(prevBusy)?.updateStatus(nextSelected.has(prevBusy), false, nextSelected.has(prevBusy) ? 1 : 0);
      }
      if (busyId !== 0) {
        this.states.get(busyId)?.updateStatus(nextSelected.has(busyId), true, nextSelected.has(busyId) ? 1 : 0);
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
      selectedCount: this.target.selectedCount,
      badgeKind: this.target.badgeKind,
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
  @Prop useContainerColumns: boolean = false;
  @Prop hostWidthVp: number = 0;
  @Prop horizontalInsetVp: number = 40;
  scroller?: Scroller;
  @State private containerW: number = 0;
  onToggle: (id: number) => void = (): void => {};
  onMore: () => void = (): void => {};

  private readonly handleToggle: (id: number) => void = (id: number): void => {
    this.onToggle(id);
  };

  private resolvedColumns(): number {
    if (this.useContainerColumns) {
      if (this.hostWidthVp > 0) {
        return forwardSheetGridColumns(this.hostWidthVp);
      }
      // 网格内宽比承载容器少两侧外距与内距共 40vp，还原为承载宽度后再套用 UED 断点，
      // 保证 390/402/414vp 为 4 列、470/520vp 为 5 列、365vp 为 3 列。
      const hostW: number = this.containerW > 0 ? (this.containerW + 40) : this.screenW;
      return forwardSheetGridColumns(hostW);
    }
    return forwardGridColumns(this.screenW - this.horizontalInsetVp);
  }

  build() {
    Grid(this.scroller) {
      LazyForEach(this.model.data, (item: TargetRowState): void => {
        GridItem() {
          TargetRowCell({ target: item, onToggle: this.handleToggle })
            .reuseId('target_cell');
        }
      }, (item: TargetRowState): string => `${item.id}`);
    }
    .columnsTemplate(forwardColumnsTemplate(this.resolvedColumns()))
    .rowsGap(4).columnsGap(4).width('100%').height('100%')
    .cachedCount(2).scrollBar(BarState.Auto)
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      if (!this.useContainerColumns) { return; }
      const w: number = Number(newArea.width);
      if (Number.isFinite(w) && w > 0 && Math.abs(w - this.containerW) >= 4) {
        this.containerW = w;
      }
    })
    .onReachEnd((): void => { this.onMore(); });
  }
}
