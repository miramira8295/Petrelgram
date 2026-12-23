import { common } from '@kit.AbilityKit';
import { BuilderNode, FrameNode, NodeController, PiPWindow, typeNode, UIContext } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { getUiAbilityContext } from '../tdkit/Globals';
import { logE, logI, logW } from '../util/log';
import {
  canPreemptPip, normalizePipDimensions, pipCloseActionOf, PipDimensions, pipPriorityOf, SystemPipKind
} from '../util/systemPipPolicy';
import { currentUIContext } from '../util/uiContext';

export interface PipAudioCardParams {
  title: string;
  subtitle: string;
  badge: string;
  accentColor: string;
}

export interface PipControlStatusSync {
  controlType: PiPWindow.PiPControlType;
  status: PiPWindow.PiPControlStatus;
  enabled?: boolean;
}

export interface SystemPipOwnerConfig {
  ownerId: string;
  kind: SystemPipKind;
  templateType: PiPWindow.PiPTemplateType;
  controlGroups: Array<PiPWindow.PiPControlGroup>;
  contentWidth: number;
  contentHeight: number;
  navigationId?: string;
  sharedNodeController?: VideoSurfaceNodeController;
  audioCard?: PipAudioCardParams;
  autoStartEnabled: boolean;
  initialControlStatuses?: Array<PipControlStatusSync>;
  onAttachPipSurface?: (surfaceId: string, width: number, height: number) => void;
  onDetachPipSurface?: (restored: boolean) => void;
  onPipRestoreStarting?: () => void;
  onPipActiveChanged?: (active: boolean, restored: boolean) => void;
  onPipDismissed?: () => void;
  onControlEvent?: (event: PiPWindow.ControlEventParam) => void;
  onPipSizeChanged?: (width: number, height: number) => void;
}

@Builder
function buildPipAudioCard(params: PipAudioCardParams) {
  Column({ space: 6 }) {
    Text(params.badge)
      .fontSize(11)
      .fontWeight(FontWeight.Medium)
      .fontColor(params.accentColor)
      .maxLines(1)
    Text(params.title)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor('#FFFFFFFF')
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
    if (params.subtitle !== '') {
      Text(params.subtitle)
        .fontSize(12)
        .fontColor('#CCFFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
  }
  .width('100%')
  .height('100%')
  .padding({ left: 12, right: 12, top: 8, bottom: 28 })
  .backgroundColor('#FF122E2B')
  .justifyContent(FlexAlign.Center)
  .alignItems(HorizontalAlign.Center)
}

export class PipAudioCardNodeController extends NodeController {
  private builderNode: BuilderNode<[PipAudioCardParams]> | null = null;
  private params: PipAudioCardParams = {
    title: '',
    subtitle: '',
    badge: '',
    accentColor: '#FF78DFBF'
  };

  update(next: PipAudioCardParams): void {
    if (
      this.params.title === next.title &&
      this.params.subtitle === next.subtitle &&
      this.params.badge === next.badge &&
      this.params.accentColor === next.accentColor
    ) {
      return;
    }
    this.params = {
      title: next.title,
      subtitle: next.subtitle,
      badge: next.badge,
      accentColor: next.accentColor
    };
    this.builderNode?.update(this.params);
  }

  override makeNode(uiContext: UIContext): FrameNode | null {
    if (this.builderNode === null) {
      this.builderNode = new BuilderNode<[PipAudioCardParams]>(uiContext);
      this.builderNode.build(wrapBuilder(buildPipAudioCard), this.params);
    } else {
      this.builderNode.update(this.params);
    }
    return this.builderNode.getFrameNode();
  }

  dispose(): void {
    this.builderNode?.dispose();
    this.builderNode = null;
  }
}

interface PipTextureVideoParams {
  componentId: string;
  controller: XComponentController;
  onLoad: () => void;
  onDestroy: () => void;
}

// 直播/通话走 libtgcalls_ohos.so 的 CPU 帧写入路径（OH_NativeWindow_GetBufferHandleFromNative
// 读取 handle->virAddr）。HarmonyOS 上 XComponentType.SURFACE 的画中画 BufferHandle 的
// virAddr 为 nullptr（仅支持硬件解码直出），只有 XComponentType.TEXTURE 提供可写 virAddr。
// 通过 PiPConfiguration.customUIController 托管 TEXTURE XComponent，与全屏直播页/通话页一致。
@Builder
function buildPipTextureVideo(params: PipTextureVideoParams) {
  XComponent({
    id: params.componentId,
    type: XComponentType.TEXTURE,
    controller: params.controller
  })
    .width('100%')
    .height('100%')
    .backgroundColor('#FF000000')
    .onLoad((): void => {
      params.onLoad();
    })
    .onDestroy((): void => {
      params.onDestroy();
    })
}

class PipTextureVideoNodeController extends NodeController {
  private builderNode: BuilderNode<[PipTextureVideoParams]> | null = null;
  private params: PipTextureVideoParams;

  constructor(params: PipTextureVideoParams) {
    super();
    this.params = params;
  }

  override makeNode(uiContext: UIContext): FrameNode | null {
    if (this.builderNode === null) {
      this.builderNode = new BuilderNode<[PipTextureVideoParams]>(uiContext);
      this.builderNode.build(wrapBuilder(buildPipTextureVideo), this.params);
    } else {
      this.builderNode.update(this.params);
    }
    return this.builderNode.getFrameNode();
  }

  dispose(): void {
    this.builderNode?.dispose();
    this.builderNode = null;
  }
}

const liveVideoSurfaceControllers: Set<VideoSurfaceNodeController> = new Set<VideoSurfaceNodeController>();
const videoSurfaceControllerById: Map<string, VideoSurfaceNodeController> = new Map<string, VideoSurfaceNodeController>();
let lastMountedVideoSurfaceController: VideoSurfaceNodeController | null = null;

function resolveVideoSurfaceController(
  surfaceId: string,
  allowUnboundFallback: boolean
): VideoSurfaceNodeController | null {
  if (surfaceId !== '') {
    const cached: VideoSurfaceNodeController | undefined = videoSurfaceControllerById.get(surfaceId);
    if (cached !== undefined && liveVideoSurfaceControllers.has(cached)) {
      return cached;
    }
    let matchedById: VideoSurfaceNodeController | null = null;
    liveVideoSurfaceControllers.forEach((ctrl: VideoSurfaceNodeController): void => {
      if (matchedById !== null) {
        return;
      }
      try {
        if (ctrl.xComponentController.getXComponentSurfaceId() === surfaceId) {
          matchedById = ctrl;
        }
      } catch (_) {}
    });
    if (matchedById !== null) {
      videoSurfaceControllerById.set(surfaceId, matchedById);
      return matchedById;
    }
  }
  if (!allowUnboundFallback) {
    return null;
  }
  if (
    lastMountedVideoSurfaceController !== null &&
    liveVideoSurfaceControllers.has(lastMountedVideoSurfaceController) &&
    !lastMountedVideoSurfaceController.hasSurfaceId()
  ) {
    if (surfaceId !== '') {
      videoSurfaceControllerById.set(surfaceId, lastMountedVideoSurfaceController);
    }
    return lastMountedVideoSurfaceController;
  }
  let unbound: VideoSurfaceNodeController | null = null;
  liveVideoSurfaceControllers.forEach((ctrl: VideoSurfaceNodeController): void => {
    if (unbound === null && !ctrl.hasSurfaceId()) {
      unbound = ctrl;
    }
  });
  if (unbound !== null) {
    if (surfaceId !== '') {
      videoSurfaceControllerById.set(surfaceId, unbound);
    }
    return unbound;
  }
  if (
    lastMountedVideoSurfaceController !== null &&
    liveVideoSurfaceControllers.has(lastMountedVideoSurfaceController)
  ) {
    if (surfaceId !== '') {
      videoSurfaceControllerById.set(surfaceId, lastMountedVideoSurfaceController);
    }
    return lastMountedVideoSurfaceController;
  }
  return null;
}

function dispatchVideoSurfaceCreated(surfaceId: string): void {
  if (surfaceId === '') {
    return;
  }
  const ctrl: VideoSurfaceNodeController | null = resolveVideoSurfaceController(surfaceId, true);
  if (ctrl !== null) {
    videoSurfaceControllerById.set(surfaceId, ctrl);
    ctrl.handleSurfaceCreated(surfaceId);
  }
}

function dispatchVideoSurfaceChanged(surfaceId: string, width: number, height: number): void {
  const ctrl: VideoSurfaceNodeController | null = resolveVideoSurfaceController(surfaceId, false);
  if (ctrl !== null) {
    ctrl.handleSurfaceChanged(surfaceId, width, height);
  }
}

function dispatchVideoSurfaceDestroyed(surfaceId: string): void {
  const ctrl: VideoSurfaceNodeController | null = resolveVideoSurfaceController(surfaceId, false);
  videoSurfaceControllerById.delete(surfaceId);
  if (ctrl !== null) {
    ctrl.handleSurfaceDestroyed(surfaceId);
  }
}

class PipSurfaceXComponentController extends XComponentController {
  onSurfaceCreated(surfaceId: string): void {
    dispatchVideoSurfaceCreated(surfaceId);
  }

  onSurfaceChanged(surfaceId: string, rect: SurfaceRect): void {
    dispatchVideoSurfaceChanged(surfaceId, Math.round(rect.surfaceWidth), Math.round(rect.surfaceHeight));
  }

  onSurfaceDestroyed(surfaceId: string): void {
    dispatchVideoSurfaceDestroyed(surfaceId);
  }
}

export class VideoSurfaceNodeController extends NodeController {
  public readonly componentId: string;
  public readonly xComponentController: XComponentController = new PipSurfaceXComponentController();
  private rootNode: FrameNode | null = null;
  private xComponentNode: typeNode.XComponent | null = null;
  private inPip: boolean = false;
  private surfaceIdValue: string = '';
  private rotationDeg: number = 0;
  private onSurfaceReadyCb: ((surfaceId: string) => void) | null = null;
  private onSurfaceSizeCb: ((width: number, height: number) => void) | null = null;

  constructor(
    componentId: string,
    onSurfaceReady?: (surfaceId: string) => void,
    onSurfaceSize?: (width: number, height: number) => void
  ) {
    super();
    this.componentId = componentId;
    this.onSurfaceReadyCb = onSurfaceReady ?? null;
    this.onSurfaceSizeCb = onSurfaceSize ?? null;
    liveVideoSurfaceControllers.add(this);
  }

  hasSurfaceId(): boolean {
    return this.surfaceIdValue !== '';
  }

  handleSurfaceCreated(sid: string): void {
    this.surfaceIdValue = sid;
    if (sid !== '' && this.onSurfaceReadyCb !== null) {
      this.onSurfaceReadyCb(sid);
    }
    this.notifySurfaceSize();
  }

  handleSurfaceChanged(sid: string, width: number, height: number): void {
    if (sid !== '' && sid !== this.surfaceIdValue) {
      this.surfaceIdValue = sid;
      if (this.onSurfaceReadyCb !== null) {
        this.onSurfaceReadyCb(sid);
      }
    }
    if (width > 0 && height > 0 && this.onSurfaceSizeCb !== null) {
      this.onSurfaceSizeCb(width, height);
    }
  }

  handleSurfaceDestroyed(sid: string): void {
    if (this.surfaceIdValue === sid) {
      this.surfaceIdValue = '';
    }
  }

  setCallbacks(
    onSurfaceReady?: (surfaceId: string) => void,
    onSurfaceSize?: (width: number, height: number) => void
  ): void {
    this.onSurfaceReadyCb = onSurfaceReady ?? null;
    this.onSurfaceSizeCb = onSurfaceSize ?? null;
  }

  surfaceId(): string {
    if (this.surfaceIdValue !== '') {
      return this.surfaceIdValue;
    }
    try {
      const sid: string = this.xComponentController.getXComponentSurfaceId();
      if (sid !== '') {
        this.surfaceIdValue = sid;
      }
      return sid;
    } catch (_) {
      return '';
    }
  }

  setRotationDeg(deg: number): void {
    this.rotationDeg = deg;
    if (this.xComponentNode !== null) {
      this.xComponentNode.attribute.rotate({ angle: deg });
    }
  }

  ensureNode(uiContext: UIContext): typeNode.XComponent {
    if (this.xComponentNode === null) {
      const node: typeNode.XComponent = typeNode.createNode(uiContext, 'XComponent', {
        type: XComponentType.SURFACE,
        controller: this.xComponentController
      });
      node.attribute
        .id(this.componentId)
        .width('100%')
        .height('100%')
        .rotate({ angle: this.rotationDeg })
        .onSizeChange((): void => {
          this.notifySurfaceSize();
        });
      this.xComponentNode = node;
    }
    return this.xComponentNode;
  }

  private notifySurfaceSize(): void {
    if (this.onSurfaceSizeCb === null) {
      return;
    }
    try {
      const rect: SurfaceRect = this.xComponentController.getXComponentSurfaceRect();
      if (rect.surfaceWidth > 0 && rect.surfaceHeight > 0) {
        this.onSurfaceSizeCb(Math.round(rect.surfaceWidth), Math.round(rect.surfaceHeight));
      }
    } catch (_) {}
  }

  detachForPip(uiContext: UIContext): typeNode.XComponent {
    const node: typeNode.XComponent = this.ensureNode(uiContext);
    if (!this.inPip) {
      this.inPip = true;
      try {
        node.getParent()?.removeChild(node);
      } catch (_) {}
      this.rebuild();
    }
    return node;
  }

  reattachFromPip(): void {
    if (!this.inPip) {
      return;
    }
    this.inPip = false;
    this.rebuild();
    this.notifySurfaceSize();
  }

  override makeNode(uiContext: UIContext): FrameNode | null {
    this.rootNode = new FrameNode(uiContext);
    this.rootNode.commonAttribute.width('100%').height('100%');
    const xComp: typeNode.XComponent = this.ensureNode(uiContext);
    if (!this.inPip) {
      lastMountedVideoSurfaceController = this;
      try {
        xComp.getParent()?.removeChild(xComp);
      } catch (_) {}
      try {
        this.rootNode.appendChild(xComp);
      } catch (_) {}
    }
    return this.rootNode;
  }

  dispose(): void {
    liveVideoSurfaceControllers.delete(this);
    if (this.surfaceIdValue !== '') {
      videoSurfaceControllerById.delete(this.surfaceIdValue);
    }
    const staleKeys: Array<string> = [];
    videoSurfaceControllerById.forEach((ctrl: VideoSurfaceNodeController, sid: string): void => {
      if (ctrl === this) {
        staleKeys.push(sid);
      }
    });
    for (let i = 0; i < staleKeys.length; i++) {
      videoSurfaceControllerById.delete(staleKeys[i]);
    }
    if (lastMountedVideoSurfaceController === this) {
      lastMountedVideoSurfaceController = null;
    }
    this.inPip = false;
    this.onSurfaceReadyCb = null;
    this.onSurfaceSizeCb = null;
    this.surfaceIdValue = '';
    try {
      this.xComponentNode?.getParent()?.removeChild(this.xComponentNode);
    } catch (_) {}
    this.rootNode?.dispose();
    this.rootNode = null;
    this.xComponentNode?.dispose();
    this.xComponentNode = null;
  }
}

interface FreePipSurfaceHandlers {
  onCreated: (surfaceId: string) => void;
  onChanged: (surfaceId: string, width: number, height: number) => void;
  onDestroyed: (surfaceId: string) => void;
}

// HarmonyOS ArkUI XComponent C++ 桥接在 OnAttachToMainTree 回调 XComponentController
// 子类的 onSurface* 时，传入的 this 可能不含 JS 子类实例字段（实机 jscrash 2026-12-22：
// `TypeError: undefined is not callable`）。与 PipSurfaceXComponentController 一致，
// 所有回调必须走模块级分发，禁止在 onSurface* 中访问 `this.` 字段。
let activeFreePipHandlers: FreePipSurfaceHandlers | null = null;

class FreePipXComponentController extends XComponentController {
  onSurfaceCreated(surfaceId: string): void {
    const handlers: FreePipSurfaceHandlers | null = activeFreePipHandlers;
    if (handlers !== null) {
      handlers.onCreated(surfaceId);
    }
  }

  onSurfaceChanged(surfaceId: string, rect: SurfaceRect): void {
    const handlers: FreePipSurfaceHandlers | null = activeFreePipHandlers;
    if (handlers !== null) {
      handlers.onChanged(surfaceId, Math.round(rect.surfaceWidth), Math.round(rect.surfaceHeight));
    }
  }

  onSurfaceDestroyed(surfaceId: string): void {
    const handlers: FreePipSurfaceHandlers | null = activeFreePipHandlers;
    if (handlers !== null) {
      handlers.onDestroyed(surfaceId);
    }
  }
}

class SystemPipManager {
  private owners: Map<string, SystemPipOwnerConfig> = new Map<string, SystemPipOwnerConfig>();
  private activeOwnerId: string | null = null;
  private controller: PiPWindow.PiPController | null = null;
  private freePipController: FreePipXComponentController | null = null;
  private freePipHandlers: FreePipSurfaceHandlers | null = null;
  private freePipTextureUiController: PipTextureVideoNodeController | null = null;
  private freePipSurfaceId: string = '';
  private freePipWidth: number = 0;
  private freePipHeight: number = 0;
  private audioCardController: PipAudioCardNodeController = new PipAudioCardNodeController();
  private pipRunning: boolean = false;
  private restoring: boolean = false;
  private attachedSurfaceId: string = '';
  private freeSurfaceReattached: boolean = true;
  private programStoppingOwnerId: string | null = null;
  private creatingGeneration: number = 0;
  private boundStructureKey: string = '';
  private activatingOwnerId: string | null = null;
  private activatingPromise: Promise<void> | null = null;
  private pendingTeardown: Promise<void> | null = null;

  isSupported(): boolean {
    try {
      return PiPWindow.isPiPEnabled();
    } catch (_) {
      return false;
    }
  }

  isRunning(ownerId?: string): boolean {
    if (!this.pipRunning) {
      return false;
    }
    if (ownerId === undefined) {
      return true;
    }
    return this.activeOwnerId === ownerId;
  }

  registerOrUpdate(config: SystemPipOwnerConfig): void {
    if (!this.isSupported()) {
      return;
    }
    const prevSame: SystemPipOwnerConfig | undefined = this.owners.get(config.ownerId);
    this.owners.set(config.ownerId, config);

    const best: SystemPipOwnerConfig | null = this.selectBestOwner();
    if (best === null) {
      return;
    }
    if (best.ownerId !== this.activeOwnerId) {
      if (this.activeOwnerId !== null) {
        const active = this.owners.get(this.activeOwnerId);
        if (active !== undefined && !canPreemptPip(active.kind, best.kind) && active.autoStartEnabled) {
          return;
        }
      }
      if (this.activatingOwnerId === best.ownerId && this.activatingPromise !== null) {
        return;
      }
      this.activateOwner(best).catch((err: Error): void => {
        logE(`SystemPipManager.activateOwner failed: ${err.message}`);
      });
      return;
    }

    if (prevSame !== undefined && this.controller !== null) {
      const nextKey: string = this.structureKeyOf(config);
      if (nextKey !== this.boundStructureKey && !this.pipRunning) {
        this.activateOwner(config).catch((err: Error): void => {
          logE(`SystemPipManager.recreate failed: ${err.message}`);
        });
        return;
      }
      this.applyIncrementalUpdates(config);
    }
  }

  unregister(ownerId: string): void {
    this.unregisterAsync(ownerId).catch((err: Error): void => {
      logE(`SystemPipManager.unregister(${ownerId}) failed: ${err.message}`);
    });
  }

  async unregisterAsync(ownerId: string): Promise<void> {
    const existing: SystemPipOwnerConfig | undefined = this.owners.get(ownerId);
    if (existing === undefined) {
      if (this.pendingTeardown !== null) {
        await this.pendingTeardown;
      }
      return;
    }
    this.owners.delete(ownerId);
    if (this.activeOwnerId === ownerId) {
      await this.teardownController(ownerId, existing);
      if (this.activeOwnerId === null && this.activatingPromise === null) {
        const next: SystemPipOwnerConfig | null = this.selectBestOwner();
        if (next !== null) {
          this.activateOwner(next).catch((err: Error): void => {
            logE(`SystemPipManager.activateNext failed: ${err.message}`);
          });
        }
      }
      return;
    }
    if (this.activatingOwnerId === ownerId && this.activatingPromise !== null) {
      this.creatingGeneration++;
      await this.activatingPromise;
      if (this.pendingTeardown !== null) {
        await this.pendingTeardown;
      }
    }
  }

  async startManual(ownerId: string, config?: SystemPipOwnerConfig): Promise<boolean> {
    if (!this.isSupported()) {
      return false;
    }
    if (config !== undefined) {
      this.registerOrUpdate(config);
    }
    const owner: SystemPipOwnerConfig | undefined = this.owners.get(ownerId);
    if (owner === undefined) {
      return false;
    }
    if (this.activatingPromise !== null) {
      await this.activatingPromise;
    }
    if (this.activeOwnerId !== ownerId || this.controller === null) {
      await this.activateOwner(owner);
    }
    const ctrl: PiPWindow.PiPController | null = this.controller;
    if (ctrl === null || this.activeOwnerId !== ownerId) {
      return false;
    }
    if (this.pipRunning) {
      return true;
    }
    try {
      await ctrl.startPiP();
      return true;
    } catch (caught) {
      const err = caught as BusinessError;
      logE(`SystemPipManager.startManual(${ownerId}) failed code=${err?.code}: ${err?.message}`);
      owner.sharedNodeController?.reattachFromPip();
      return false;
    }
  }

  async stopOwner(ownerId: string): Promise<void> {
    if (this.activeOwnerId !== ownerId || this.controller === null || !this.pipRunning) {
      return;
    }
    const owner: SystemPipOwnerConfig | undefined = this.owners.get(ownerId);
    this.programStoppingOwnerId = ownerId;
    try {
      await this.controller.stopPiP();
    } catch (caught) {
      const err = caught as BusinessError;
      logW(`SystemPipManager.stopOwner(${ownerId}) code=${err?.code}: ${err?.message}`);
    } finally {
      this.finishPipStop(owner, false);
    }
  }

  async stopAll(): Promise<void> {
    const activeId = this.activeOwnerId;
    const owner = activeId !== null ? this.owners.get(activeId) : undefined;
    this.owners.clear();
    await this.teardownController(activeId, owner);
  }

  updateControlStatus(
    ownerId: string,
    controlType: PiPWindow.PiPControlType,
    status: PiPWindow.PiPControlStatus
  ): void {
    if (this.activeOwnerId !== ownerId || this.controller === null) {
      return;
    }
    try {
      this.controller.updatePiPControlStatus(controlType, status);
    } catch (_) {}
  }

  updateContentSize(ownerId: string, width: number, height: number): void {
    const owner = this.owners.get(ownerId);
    if (owner === undefined) {
      return;
    }
    owner.contentWidth = width;
    owner.contentHeight = height;
    if (this.activeOwnerId !== ownerId || this.controller === null) {
      return;
    }
    const dims: PipDimensions = normalizePipDimensions(width, height, owner.audioCard !== undefined);
    try {
      this.controller.updateContentSize(dims.width, dims.height);
    } catch (_) {}
  }

  private selectBestOwner(): SystemPipOwnerConfig | null {
    let chosen: SystemPipOwnerConfig | null = null;
    this.owners.forEach((candidate: SystemPipOwnerConfig): void => {
      if (chosen === null) {
        chosen = candidate;
        return;
      }
      if (candidate.autoStartEnabled !== chosen.autoStartEnabled) {
        if (candidate.autoStartEnabled) {
          chosen = candidate;
        }
        return;
      }
      if (pipPriorityOf(candidate.kind) > pipPriorityOf(chosen.kind)) {
        chosen = candidate;
      }
    });
    return chosen;
  }

  private structureKeyOf(c: SystemPipOwnerConfig): string {
    const hasShared = c.sharedNodeController !== undefined ? 'node' : 'xcomp';
    const hasAudio = c.audioCard !== undefined ? 'audio' : 'video';
    return `${c.ownerId}:${c.kind}:${c.templateType}:${c.controlGroups.join(',')}:${hasShared}:${hasAudio}`;
  }

  private applyIncrementalUpdates(config: SystemPipOwnerConfig): void {
    const ctrl = this.controller;
    if (ctrl === null) {
      return;
    }
    try {
      ctrl.setAutoStartEnabled(config.autoStartEnabled);
    } catch (_) {}
    if (config.audioCard !== undefined) {
      this.audioCardController.update(config.audioCard);
    } else {
      const dims = normalizePipDimensions(config.contentWidth, config.contentHeight, false);
      try {
        ctrl.updateContentSize(dims.width, dims.height);
      } catch (_) {}
    }
    if (config.initialControlStatuses !== undefined) {
      for (let i = 0; i < config.initialControlStatuses.length; i++) {
        const s = config.initialControlStatuses[i];
        try {
          ctrl.updatePiPControlStatus(s.controlType, s.status);
          if (s.enabled !== undefined) {
            ctrl.setPiPControlEnabled(s.controlType, s.enabled);
          }
        } catch (_) {}
      }
    }
  }

  private async activateOwner(owner: SystemPipOwnerConfig): Promise<void> {
    if (this.activatingOwnerId === owner.ownerId && this.activatingPromise !== null) {
      await this.activatingPromise;
      return;
    }
    const runPromise: Promise<void> = this.performActivateOwner(owner);
    this.activatingOwnerId = owner.ownerId;
    this.activatingPromise = runPromise;
    try {
      await runPromise;
    } finally {
      if (this.activatingPromise === runPromise) {
        this.activatingPromise = null;
        this.activatingOwnerId = null;
      }
    }
  }

  private async performActivateOwner(owner: SystemPipOwnerConfig): Promise<void> {
    const previousId = this.activeOwnerId;
    const previousOwner = previousId !== null ? this.owners.get(previousId) : undefined;
    if (this.controller !== null) {
      await this.teardownController(previousId, previousOwner);
    } else if (this.pendingTeardown !== null) {
      await this.pendingTeardown;
    }

    const gen: number = ++this.creatingGeneration;
    const abilityContext: common.UIAbilityContext | null = getUiAbilityContext();
    const uiContext: UIContext | null = currentUIContext();
    if (abilityContext === null) {
      logW('SystemPipManager.activateOwner skipped: UIAbilityContext not ready');
      return;
    }

    const useAudioCard: boolean = owner.audioCard !== undefined;
    const useTexturePip: boolean = owner.sharedNodeController === undefined && !useAudioCard;
    if (useAudioCard && owner.audioCard !== undefined) {
      this.audioCardController.update(owner.audioCard);
    }
    const dims: PipDimensions = normalizePipDimensions(owner.contentWidth, owner.contentHeight, useAudioCard);
    let createdFreeController: FreePipXComponentController | null = null;
    let createdFreeHandlers: FreePipSurfaceHandlers | null = null;
    let createdTextureUiController: PipTextureVideoNodeController | null = null;
    if (useTexturePip) {
      createdFreeController = new FreePipXComponentController();
      createdFreeHandlers = {
        onCreated: (surfaceId: string): void => {
          if (gen !== this.creatingGeneration) { return; }
          this.handleFreePipSurfaceCreated(surfaceId);
        },
        onChanged: (surfaceId: string, width: number, height: number): void => {
          if (gen !== this.creatingGeneration) { return; }
          this.handleFreePipSurfaceChanged(surfaceId, width, height);
        },
        onDestroyed: (surfaceId: string): void => {
          if (gen !== this.creatingGeneration) { return; }
          this.handleFreePipSurfaceDestroyed(surfaceId);
        }
      };
      activeFreePipHandlers = createdFreeHandlers;
      const boundCtrl: FreePipXComponentController = createdFreeController;
      createdTextureUiController = new PipTextureVideoNodeController({
        componentId: `pip_texture_${gen}`,
        controller: boundCtrl,
        onLoad: (): void => {
          if (gen !== this.creatingGeneration) { return; }
          let sid: string = '';
          try {
            sid = boundCtrl.getXComponentSurfaceId();
          } catch (_) {}
          if (sid !== '') {
            this.handleFreePipSurfaceCreated(sid);
          }
        },
        onDestroy: (): void => {
          if (gen !== this.creatingGeneration) { return; }
          if (this.freePipSurfaceId !== '') {
            this.handleFreePipSurfaceDestroyed(this.freePipSurfaceId);
          }
        }
      });
    }
    const pipConfig: PiPWindow.PiPConfiguration = {
      context: abilityContext,
      componentController: owner.sharedNodeController !== undefined
        ? owner.sharedNodeController.xComponentController
        : new XComponentController(),
      templateType: owner.templateType,
      contentWidth: dims.width,
      contentHeight: dims.height,
      controlGroups: owner.controlGroups.slice(0, 3)
    };
    if (owner.navigationId !== undefined && owner.navigationId !== '') {
      pipConfig.navigationId = owner.navigationId;
    }
    if (useAudioCard) {
      pipConfig.customUIController = this.audioCardController;
    } else if (createdTextureUiController !== null) {
      pipConfig.customUIController = createdTextureUiController;
    }

    let created: PiPWindow.PiPController;
    try {
      if (owner.sharedNodeController !== undefined && uiContext !== null) {
        const contentNode: typeNode.XComponent = owner.sharedNodeController.ensureNode(uiContext);
        created = await PiPWindow.create(pipConfig, contentNode);
      } else {
        this.freePipSurfaceId = '';
        this.freePipWidth = 0;
        this.freePipHeight = 0;
        created = await PiPWindow.create(pipConfig);
      }
    } catch (caught) {
      if (createdFreeHandlers !== null && activeFreePipHandlers === createdFreeHandlers) {
        activeFreePipHandlers = null;
      }
      if (createdTextureUiController !== null) {
        try { createdTextureUiController.dispose(); } catch (_) {}
      }
      const err = caught as BusinessError;
      logE(`SystemPipManager.create(${owner.ownerId}) failed code=${err?.code}: ${err?.message}`);
      return;
    }

    if (gen !== this.creatingGeneration || !this.owners.has(owner.ownerId)) {
      if (createdFreeHandlers !== null && activeFreePipHandlers === createdFreeHandlers) {
        activeFreePipHandlers = null;
      }
      this.releaseDetachedController(created, createdTextureUiController);
      return;
    }

    const latest: SystemPipOwnerConfig = this.owners.get(owner.ownerId) ?? owner;
    this.activeOwnerId = owner.ownerId;
    this.controller = created;
    this.freePipController = createdFreeController;
    this.freePipHandlers = createdFreeHandlers;
    this.freePipTextureUiController = createdTextureUiController;
    this.boundStructureKey = this.structureKeyOf(latest);
    this.attachedSurfaceId = '';
    this.restoring = false;
    this.freeSurfaceReattached = true;

    created.on('stateChange', (state: PiPWindow.PiPState, reason: string): void => {
      this.handleStateChange(owner.ownerId, state, reason);
    });
    created.on('controlEvent', (event: PiPWindow.ControlEventParam): void => {
      const current = this.owners.get(owner.ownerId);
      current?.onControlEvent?.(event);
    });
    try {
      created.on('pipWindowSizeChange', (size: PiPWindow.PiPWindowSize): void => {
        const current = this.owners.get(owner.ownerId);
        current?.onPipSizeChanged?.(Math.round(size.width), Math.round(size.height));
      });
    } catch (_) {}

    this.applyIncrementalUpdates(latest);
    logI(`SystemPipManager armed owner=${latest.ownerId} kind=${latest.kind} auto=${latest.autoStartEnabled}`);
  }

  private handleStateChange(ownerId: string, state: PiPWindow.PiPState, _reason: string): void {
    const owner: SystemPipOwnerConfig | undefined = this.owners.get(ownerId);
    if (owner === undefined || this.activeOwnerId !== ownerId) {
      return;
    }
    if (state === PiPWindow.PiPState.ABOUT_TO_START) {
      this.restoring = false;
      this.pipRunning = true;
      this.freeSurfaceReattached = false;
      if (owner.sharedNodeController !== undefined) {
        const ui = currentUIContext();
        if (ui !== null) {
          owner.sharedNodeController.detachForPip(ui);
        }
        owner.onPipActiveChanged?.(true, false);
      } else {
        owner.onPipActiveChanged?.(true, false);
        this.tryAttachFreePipSurface(owner);
      }
      return;
    }
    if (state === PiPWindow.PiPState.STARTED) {
      this.pipRunning = true;
      if (owner.sharedNodeController === undefined) {
        this.tryAttachFreePipSurface(owner);
      }
      return;
    }
    if (state === PiPWindow.PiPState.ABOUT_TO_RESTORE) {
      this.restoring = true;
      if (owner.sharedNodeController === undefined && !this.freeSurfaceReattached) {
        this.freeSurfaceReattached = true;
        owner.onDetachPipSurface?.(true);
      }
      owner.onPipRestoreStarting?.();
      return;
    }
    if (state === PiPWindow.PiPState.ABOUT_TO_STOP) {
      if (owner.sharedNodeController !== undefined) {
        owner.sharedNodeController.reattachFromPip();
      } else if (!this.freeSurfaceReattached) {
        this.freeSurfaceReattached = true;
        owner.onDetachPipSurface?.(this.restoring);
      }
      return;
    }
    if (state === PiPWindow.PiPState.STOPPED || state === PiPWindow.PiPState.ERROR) {
      const restored: boolean = this.restoring;
      const programStopped: boolean = this.programStoppingOwnerId === ownerId;
      this.restoring = false;
      if (programStopped) {
        this.programStoppingOwnerId = null;
      }
      this.finishPipStop(owner, restored);
      if (!restored && !programStopped && state === PiPWindow.PiPState.STOPPED &&
        pipCloseActionOf(owner.kind) !== 'hide_only') {
        owner.onPipDismissed?.();
      }
    }
  }

  private finishPipStop(owner: SystemPipOwnerConfig | undefined, restored: boolean): void {
    const wasRunning: boolean = this.pipRunning;
    this.pipRunning = false;
    this.attachedSurfaceId = '';
    if (owner !== undefined) {
      if (owner.sharedNodeController !== undefined) {
        owner.sharedNodeController.reattachFromPip();
      } else if (!this.freeSurfaceReattached) {
        this.freeSurfaceReattached = true;
        owner.onDetachPipSurface?.(restored);
      }
      if (wasRunning) {
        owner.onPipActiveChanged?.(false, restored);
      }
    }
  }

  private handleFreePipSurfaceCreated(surfaceId: string): void {
    if (surfaceId === '') {
      return;
    }
    this.freePipSurfaceId = surfaceId;
    try {
      const rect: SurfaceRect | undefined = this.freePipController?.getXComponentSurfaceRect();
      if (rect !== undefined && rect.surfaceWidth > 0 && rect.surfaceHeight > 0) {
        this.freePipWidth = Math.round(rect.surfaceWidth);
        this.freePipHeight = Math.round(rect.surfaceHeight);
      }
    } catch (_) {}
    if (this.activeOwnerId === null) {
      return;
    }
    const owner: SystemPipOwnerConfig | undefined = this.owners.get(this.activeOwnerId);
    if (owner !== undefined && owner.sharedNodeController === undefined) {
      this.tryAttachFreePipSurface(owner);
    }
  }

  private handleFreePipSurfaceChanged(surfaceId: string, width: number, height: number): void {
    if (surfaceId !== '') {
      this.freePipSurfaceId = surfaceId;
    }
    if (width > 0 && height > 0) {
      this.freePipWidth = width;
      this.freePipHeight = height;
    }
    if (this.activeOwnerId === null) {
      return;
    }
    const owner: SystemPipOwnerConfig | undefined = this.owners.get(this.activeOwnerId);
    if (owner === undefined || owner.sharedNodeController !== undefined || owner.audioCard !== undefined) {
      return;
    }
    if (this.freePipSurfaceId !== '' && this.attachedSurfaceId !== this.freePipSurfaceId) {
      this.tryAttachFreePipSurface(owner);
    } else if (width > 0 && height > 0) {
      owner.onPipSizeChanged?.(width, height);
    }
  }

  private handleFreePipSurfaceDestroyed(surfaceId: string): void {
    if (this.freePipSurfaceId === surfaceId) {
      this.freePipSurfaceId = '';
      this.freePipWidth = 0;
      this.freePipHeight = 0;
    }
    if (this.attachedSurfaceId === surfaceId) {
      this.attachedSurfaceId = '';
    }
  }

  private tryAttachFreePipSurface(owner: SystemPipOwnerConfig): void {
    if (owner.onAttachPipSurface === undefined || owner.audioCard !== undefined) {
      return;
    }
    try {
      let sid: string = this.freePipSurfaceId;
      if (sid === '' && this.freePipController !== null) {
        sid = this.freePipController.getXComponentSurfaceId();
        if (sid !== '') {
          this.freePipSurfaceId = sid;
        }
      }
      if (sid === '' || sid === this.attachedSurfaceId) {
        return;
      }
      let rectW: number = this.freePipWidth;
      let rectH: number = this.freePipHeight;
      if ((rectW <= 0 || rectH <= 0) && this.freePipController !== null) {
        try {
          const rect: SurfaceRect = this.freePipController.getXComponentSurfaceRect();
          if (rect.surfaceWidth > 0 && rect.surfaceHeight > 0) {
            rectW = Math.round(rect.surfaceWidth);
            rectH = Math.round(rect.surfaceHeight);
            this.freePipWidth = rectW;
            this.freePipHeight = rectH;
          }
        } catch (_) {}
      }
      const dims = normalizePipDimensions(owner.contentWidth, owner.contentHeight, false);
      const w: number = rectW > 0 ? rectW : dims.width;
      const h: number = rectH > 0 ? rectH : dims.height;
      this.attachedSurfaceId = sid;
      logI(`SystemPipManager free surface attached owner=${owner.ownerId} sid=${sid} ${w}x${h}`);
      owner.onAttachPipSurface(sid, w, h);
    } catch (_) {}
  }

  private async teardownController(
    ownerId: string | null,
    owner: SystemPipOwnerConfig | undefined
  ): Promise<void> {
    const prior: Promise<void> | null = this.pendingTeardown;
    this.creatingGeneration++;
    const ctrl = this.controller;
    const oldHandlers = this.freePipHandlers;
    const oldTextureUi = this.freePipTextureUiController;
    this.controller = null;
    this.freePipController = null;
    this.freePipHandlers = null;
    this.freePipTextureUiController = null;
    if (oldHandlers !== null && activeFreePipHandlers === oldHandlers) {
      activeFreePipHandlers = null;
    }
    this.freePipSurfaceId = '';
    this.freePipWidth = 0;
    this.freePipHeight = 0;
    this.activeOwnerId = null;
    this.boundStructureKey = '';
    const wasRunning = this.pipRunning;
    const runPromise: Promise<void> = (async (): Promise<void> => {
      if (prior !== null) {
        await prior;
      }
      if (ctrl !== null) {
        try {
          ctrl.setAutoStartEnabled(false);
        } catch (_) {}
        if (wasRunning && ownerId !== null) {
          this.programStoppingOwnerId = ownerId;
          try {
            await ctrl.stopPiP();
          } catch (_) {}
        }
        this.detachControllerListeners(ctrl);
      }
      this.programStoppingOwnerId = null;
      this.finishPipStop(owner, false);
      if (oldTextureUi !== null) {
        try { oldTextureUi.dispose(); } catch (_) {}
      }
    })();
    this.pendingTeardown = runPromise;
    try {
      await runPromise;
    } finally {
      if (this.pendingTeardown === runPromise) {
        this.pendingTeardown = null;
      }
    }
  }

  private releaseDetachedController(
    ctrl: PiPWindow.PiPController,
    textureUi: PipTextureVideoNodeController | null = null
  ): void {
    try {
      ctrl.setAutoStartEnabled(false);
      this.detachControllerListeners(ctrl);
      ctrl.stopPiP().catch((): void => {}).finally((): void => {
        if (textureUi !== null) {
          try { textureUi.dispose(); } catch (_) {}
        }
      });
    } catch (_) {
      if (textureUi !== null) {
        try { textureUi.dispose(); } catch (_) {}
      }
    }
  }

  private detachControllerListeners(ctrl: PiPWindow.PiPController): void {
    try {
      ctrl.off('stateChange');
      ctrl.off('controlEvent');
      ctrl.off('pipWindowSizeChange');
    } catch (_) {}
  }
}

export const systemPipManager: SystemPipManager = new SystemPipManager();
