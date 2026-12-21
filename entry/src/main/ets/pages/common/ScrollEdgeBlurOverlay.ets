import {
  BLUR_MAX_VP,
  EDGE_BLUR_BOTTOM_BAND_VP,
  EDGE_BLUR_TOP_BAND_VP,
  EdgeBlurSlice,
  edgeBlurSlices
} from '../../util/scrollEdgeBlur';

/**
 * 局部边缘渐隐模糊覆盖层（4 条互不重叠的水平切片）。
 *
 * 替代挂在整屏列表 Stack 上的 `linearGradientBlur`：
 *   - 模糊像素面积只覆盖边缘 118vp，不把整块列表（`W×2374`）拖入离屏滤镜链路；
 *   - 调用方在页面转场或开关关闭时通过 `if` 直接卸载本组件，彻底释放 Rosen 滤镜节点；
 *   - 不叠加任何固定底色/雾白遮罩，适配浅色、深色、玻璃和任意壁纸。
 */
@Component
export struct ScrollEdgeBlurOverlay {
  @Prop showTop: boolean = false;
  @Prop showBottom: boolean = false;
  @Prop maxRadiusPx: number = BLUR_MAX_VP;

  build() {
    Column() {
      if (this.showTop) {
        Column() {
          ForEach(
            edgeBlurSlices('top', this.maxRadiusPx),
            (slice: EdgeBlurSlice) => {
              Column()
                .width('100%')
                .height(slice.heightVp)
                .backdropBlur(slice.radiusPx)
                .hitTestBehavior(HitTestMode.None);
            },
            (slice: EdgeBlurSlice, index: number): string => `t:${index}:${slice.heightVp}:${slice.radiusPx}`
          );
        }
        .width('100%')
        .height(EDGE_BLUR_TOP_BAND_VP)
        .hitTestBehavior(HitTestMode.None);
      }

      Blank()
        .layoutWeight(1)
        .hitTestBehavior(HitTestMode.None);

      if (this.showBottom) {
        Column() {
          ForEach(
            edgeBlurSlices('bottom', this.maxRadiusPx),
            (slice: EdgeBlurSlice) => {
              Column()
                .width('100%')
                .height(slice.heightVp)
                .backdropBlur(slice.radiusPx)
                .hitTestBehavior(HitTestMode.None);
            },
            (slice: EdgeBlurSlice, index: number): string => `b:${index}:${slice.heightVp}:${slice.radiusPx}`
          );
        }
        .width('100%')
        .height(EDGE_BLUR_BOTTOM_BAND_VP)
        .hitTestBehavior(HitTestMode.None);
      }
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.None)
    .enabled(false)
    .focusable(false)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM]);
  }
}
