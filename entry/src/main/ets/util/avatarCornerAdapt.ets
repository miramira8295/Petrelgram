// 预裁圆形头像的像素级识别与智能补角算法（纯函数，零 ArkUI / ImageKit 依赖）。
//
// 背景：Telegram 很多频道、机器人和用户上传的是「纯圆头像 + 四角填白/填黑/透明」的方形图。
// 当客户端按圆角矩形裁切显示时，内切圆以外的四个角会露出刺眼的白/黑三角。
//
// 处理策略（在 TaskPool 离线解码阶段执行一次，结果随 PixelMap 缓存复用，滑动零开销）：
//   1. 严格几何检测：4 个外角为纯白/纯黑/透明底 + 4 条主轴方向（0°/90°/180°/270°）有真实内容 +
//      4 条对角线外缘（45°/135°/225°/315°）落回角底色 + 圆周半径一致，杜绝误判普通照片或白底方形卡片。
//   2. 若内切圆外环颜色单一（绝大多数机器人/频道/品牌圆标）：在 RGBA_8888 缓冲上原位用外环主色补齐四角，
//      并平滑消除 1–2px 抗锯齿白边，输出饱满完整的圆角矩形图标（一像素不裁 Logo）。
//   3. 若内切圆外环为复杂多色/照片：不强行填单色，返回 circle_fallback，由 AvatarView 自动切换为纯圆裁切，
//      切净四个空白角且不裁切主体。

export type AvatarCornerAdaptKind = 'normal' | 'filled_squircle' | 'circle_fallback';

export interface AvatarCornerAdaptResult {
  kind: AvatarCornerAdaptKind;
  modified: boolean;
  rimR: number;
  rimG: number;
  rimB: number;
  radiusRatio: number;
}

function normalResult(): AvatarCornerAdaptResult {
  return {
    kind: 'normal',
    modified: false,
    rimR: 0,
    rimG: 0,
    rimB: 0,
    radiusRatio: 0
  };
}

function clampInt(v: number, lo: number, hi: number): number {
  const i: number = Math.round(v);
  if (i < lo) { return lo; }
  if (i > hi) { return hi; }
  return i;
}

function rgbDist(r1: number, g1: number, b1: number, r2: number, g2: number, b2: number): number {
  const dr: number = r1 - r2;
  const dg: number = g1 - g2;
  const db: number = b1 - b2;
  return Math.sqrt(dr * dr + dg * dg + db * db);
}

function medianOf(values: number[]): number {
  if (values.length === 0) { return 0; }
  const sorted: number[] = values.slice().sort((a: number, b: number): number => a - b);
  return sorted[Math.floor(sorted.length / 2)];
}

// 点 P 到线段 A→B 的欧氏距离（用于判断抗锯齿边缘像素是否处于「主体色 ↔ 角底色」的混合带上）。
function distToSegmentRgb(
  pr: number, pg: number, pb: number,
  ar: number, ag: number, ab: number,
  br: number, bg: number, bb: number
): number {
  const vx: number = br - ar;
  const vy: number = bg - ag;
  const vz: number = bb - ab;
  const lenSq: number = vx * vx + vy * vy + vz * vz;
  if (lenSq <= 1e-6) {
    return rgbDist(pr, pg, pb, ar, ag, ab);
  }
  const tRaw: number = ((pr - ar) * vx + (pg - ag) * vy + (pb - ab) * vz) / lenSq;
  const t: number = tRaw < 0 ? 0 : (tRaw > 1 ? 1 : tRaw);
  return rgbDist(pr, pg, pb, ar + vx * t, ag + vy * t, ab + vz * t);
}

export function adaptCircularAvatarRgba(
  rgba: Uint8Array, width: number, height: number
): AvatarCornerAdaptResult {
  if (width < 24 || height < 24 || rgba.length < width * height * 4) {
    return normalResult();
  }
  const aspect: number = width / height;
  if (aspect < 0.9 || aspect > 1.1) {
    return normalResult();
  }

  // 1) 采样 4 个外角（每角 3 点，共 12 点），判断是否纯透明或纯白/纯黑中性底色。
  const cornerFracs: number[] = [0.02, 0.05, 0.08];
  const cornerRs: number[] = [];
  const cornerGs: number[] = [];
  const cornerBs: number[] = [];
  let transparentCount: number = 0;
  let opaqueCount: number = 0;

  for (let c: number = 0; c < 4; c++) {
    const rightSide: boolean = (c === 1 || c === 3);
    const bottomSide: boolean = (c === 2 || c === 3);
    for (let fIdx: number = 0; fIdx < cornerFracs.length; fIdx++) {
      const f: number = cornerFracs[fIdx];
      const px: number = clampInt(rightSide ? (width - 1) * (1 - f) : (width - 1) * f, 0, width - 1);
      const py: number = clampInt(bottomSide ? (height - 1) * (1 - f) : (height - 1) * f, 0, height - 1);
      const off: number = (py * width + px) * 4;
      const a: number = rgba[off + 3];
      if (a <= 25) {
        transparentCount++;
      } else if (a >= 220) {
        opaqueCount++;
        cornerRs.push(rgba[off]);
        cornerGs.push(rgba[off + 1]);
        cornerBs.push(rgba[off + 2]);
      }
    }
  }

  const matteTransparent: boolean = transparentCount === 12;
  let matteR: number = 255;
  let matteG: number = 255;
  let matteB: number = 255;

  if (!matteTransparent) {
    if (opaqueCount < 12) {
      return normalResult();
    }
    let minR: number = 255;
    let maxR: number = 0;
    let minG: number = 255;
    let maxG: number = 0;
    let minB: number = 255;
    let maxB: number = 0;
    let sumR: number = 0;
    let sumG: number = 0;
    let sumB: number = 0;
    for (let i: number = 0; i < 12; i++) {
      const r: number = cornerRs[i];
      const g: number = cornerGs[i];
      const b: number = cornerBs[i];
      if (r < minR) { minR = r; }
      if (r > maxR) { maxR = r; }
      if (g < minG) { minG = g; }
      if (g > maxG) { maxG = g; }
      if (b < minB) { minB = b; }
      if (b > maxB) { maxB = b; }
      sumR += r;
      sumG += g;
      sumB += b;
    }
    if ((maxR - minR) > 18 || (maxG - minG) > 18 || (maxB - minB) > 18) {
      return normalResult();
    }
    matteR = Math.round(sumR / 12);
    matteG = Math.round(sumG / 12);
    matteB = Math.round(sumB / 12);
    const sat: number = Math.max(matteR, matteG, matteB) - Math.min(matteR, matteG, matteB);
    const luma: number = 0.299 * matteR + 0.587 * matteG + 0.114 * matteB;
    // 只针对明显的浅白/纯黑中性角底触发，避免把深蓝/草绿风景照的四边误判成空白角。
    if (sat > 24 || (luma < 222 && luma > 30)) {
      return normalResult();
    }
  }

  const cx: number = (width - 1) * 0.5;
  const cy: number = (height - 1) * 0.5;
  const halfR: number = Math.min(width, height) * 0.5;

  const isMattePixel = (px: number, py: number, tol: number): boolean => {
    const x: number = clampInt(px, 0, width - 1);
    const y: number = clampInt(py, 0, height - 1);
    const off: number = (y * width + x) * 4;
    const a: number = rgba[off + 3];
    if (matteTransparent) {
      return a <= 30;
    }
    if (a <= 30) {
      return true;
    }
    return rgbDist(rgba[off], rgba[off + 1], rgba[off + 2], matteR, matteG, matteB) <= tol;
  };

  // 2) 四条主轴（上/下/左/右 0.86R 处）必须都有非角底内容（过滤白底中间小图标/文字卡）。
  const cardinalAngles: number[] = [0, Math.PI * 0.5, Math.PI, Math.PI * 1.5];
  for (let i: number = 0; i < cardinalAngles.length; i++) {
    const ang: number = cardinalAngles[i];
    const sx: number = cx + Math.cos(ang) * (halfR * 0.86);
    const sy: number = cy + Math.sin(ang) * (halfR * 0.86);
    if (isMattePixel(sx, sy, 28)) {
      return normalResult();
    }
  }

  // 3) 四条对角线圆外（1.06R）与角弧（1.12R）必须为角底色（过滤正常方形构图/风景照）。
  const diagAngles: number[] = [Math.PI * 0.25, Math.PI * 0.75, Math.PI * 1.25, Math.PI * 1.75];
  for (let i: number = 0; i < diagAngles.length; i++) {
    const ang: number = diagAngles[i];
    if (!isMattePixel(cx + Math.cos(ang) * (halfR * 1.06), cy + Math.sin(ang) * (halfR * 1.06), 26)) {
      return normalResult();
    }
  }
  const arcOffsets: number[] = [-0.18, 0, 0.18];
  let outerArcMatte: number = 0;
  for (let i: number = 0; i < diagAngles.length; i++) {
    for (let j: number = 0; j < arcOffsets.length; j++) {
      const ang: number = diagAngles[i] + arcOffsets[j];
      const sx: number = cx + Math.cos(ang) * (halfR * 1.12);
      const sy: number = cy + Math.sin(ang) * (halfR * 1.12);
      if (isMattePixel(sx, sy, 26)) {
        outerArcMatte++;
      }
    }
  }
  if (outerArcMatte < 11) {
    return normalResult();
  }

  // 4) 内圆环（0.84R，24 点）大部分应为不透明非角底内容。
  let innerSolidCount: number = 0;
  for (let i: number = 0; i < 24; i++) {
    const ang: number = (i * Math.PI * 2) / 24;
    const sx: number = cx + Math.cos(ang) * (halfR * 0.84);
    const sy: number = cy + Math.sin(ang) * (halfR * 0.84);
    const x: number = clampInt(sx, 0, width - 1);
    const y: number = clampInt(sy, 0, height - 1);
    const off: number = (y * width + x) * 4;
    if (rgba[off + 3] >= 200 && !isMattePixel(x, y, 28)) {
      innerSolidCount++;
    }
  }
  if (innerSolidCount < 20) {
    return normalResult();
  }

  // 5) 沿 8 条射线向内扫描，精测真实内切圆半径并验证圆度对称性。
  const probeAngles: number[] = [
    Math.PI * 0.25, Math.PI * 0.75, Math.PI * 1.25, Math.PI * 1.75,
    Math.PI * 0.125, Math.PI * 0.625, Math.PI * 1.125, Math.PI * 1.625
  ];
  const detectedRadii: number[] = [];
  for (let i: number = 0; i < probeAngles.length; i++) {
    const ang: number = probeAngles[i];
    const cosA: number = Math.cos(ang);
    const sinA: number = Math.sin(ang);
    let foundR: number = -1;
    const startR: number = halfR * 1.04;
    const endR: number = halfR * 0.76;
    for (let r: number = startR; r >= endR; r -= 0.5) {
      const px: number = cx + cosA * r;
      const py: number = cy + sinA * r;
      if (px < 0 || px > width - 1 || py < 0 || py > height - 1) {
        continue;
      }
      if (!isMattePixel(px, py, 30)) {
        foundR = r;
        break;
      }
    }
    if (foundR < 0) {
      return normalResult();
    }
    detectedRadii.push(foundR);
  }
  const sortedRadii: number[] = detectedRadii.slice().sort((a: number, b: number): number => a - b);
  const rCircle: number = sortedRadii[Math.floor(sortedRadii.length / 2)];
  const rSpread: number = sortedRadii[sortedRadii.length - 1] - sortedRadii[0];
  if (rCircle < halfR * 0.84 || rCircle > halfR * 1.02 || rSpread > halfR * 0.08) {
    return normalResult();
  }

  // 6) 采样内圆边缘环（32 点）评估是否单色圆标，决定「智能补角」或「退回纯圆」。
  const rimInset: number = Math.max(2.5, halfR * 0.045);
  const rRim: number = Math.max(4, rCircle - rimInset);
  const rimRs: number[] = [];
  const rimGs: number[] = [];
  const rimBs: number[] = [];
  for (let i: number = 0; i < 32; i++) {
    const ang: number = (i * Math.PI * 2) / 32;
    const x: number = clampInt(cx + Math.cos(ang) * rRim, 0, width - 1);
    const y: number = clampInt(cy + Math.sin(ang) * rRim, 0, height - 1);
    const off: number = (y * width + x) * 4;
    if (rgba[off + 3] >= 200) {
      rimRs.push(rgba[off]);
      rimGs.push(rgba[off + 1]);
      rimBs.push(rgba[off + 2]);
    }
  }
  if (rimRs.length < 24) {
    return {
      kind: 'circle_fallback',
      modified: false,
      rimR: 0,
      rimG: 0,
      rimB: 0,
      radiusRatio: rCircle / halfR
    };
  }
  const rimR: number = medianOf(rimRs);
  const rimG: number = medianOf(rimGs);
  const rimB: number = medianOf(rimBs);

  const rimDists: number[] = [];
  for (let i: number = 0; i < rimRs.length; i++) {
    rimDists.push(rgbDist(rimRs[i], rimGs[i], rimBs[i], rimR, rimG, rimB));
  }
  rimDists.sort((a: number, b: number): number => a - b);
  const p85Idx: number = Math.min(rimDists.length - 1, Math.floor(rimDists.length * 0.85));
  const rimUniform: boolean = rimDists[p85Idx] <= 28;

  if (!rimUniform) {
    // 复杂多色照片圆图：不填单色，退回纯圆切掉四个白角。
    return {
      kind: 'circle_fallback',
      modified: false,
      rimR,
      rimG,
      rimB,
      radiusRatio: rCircle / halfR
    };
  }

  // 7) 单色圆标原位智能补角 + 抗锯齿边缘去白边：保留 100% 饱满圆角矩形且零裁切 Logo。
  const innerFeather: number = rCircle - 2.2;
  const outerHard: number = rCircle + 0.5;
  const featherSpan: number = outerHard - innerFeather;

  for (let y: number = 0; y < height; y++) {
    const dy: number = y - cy;
    const dySq: number = dy * dy;
    const rowOff: number = y * width * 4;
    for (let x: number = 0; x < width; x++) {
      const dx: number = x - cx;
      const dSq: number = dx * dx + dySq;
      if (dSq < innerFeather * innerFeather) {
        continue;
      }
      const off: number = rowOff + x * 4;
      const d: number = Math.sqrt(dSq);
      if (d >= outerHard) {
        rgba[off] = rimR;
        rgba[off + 1] = rimG;
        rgba[off + 2] = rimB;
        rgba[off + 3] = 255;
        continue;
      }
      // 抗锯齿过渡带 [rCircle - 2.2, rCircle + 0.5]
      if (matteTransparent) {
        const aNorm: number = rgba[off + 3] / 255;
        const invA: number = 1 - aNorm;
        rgba[off] = clampInt(rgba[off] * aNorm + rimR * invA, 0, 255);
        rgba[off + 1] = clampInt(rgba[off + 1] * aNorm + rimG * invA, 0, 255);
        rgba[off + 2] = clampInt(rgba[off + 2] * aNorm + rimB * invA, 0, 255);
        rgba[off + 3] = 255;
      } else {
        const pr: number = rgba[off];
        const pg: number = rgba[off + 1];
        const pb: number = rgba[off + 2];
        const onMixLine: boolean =
          distToSegmentRgb(pr, pg, pb, rimR, rimG, rimB, matteR, matteG, matteB) <= 34;
        if (onMixLine || d >= rCircle - 0.6) {
          const t: number = Math.max(0, Math.min(1, (d - innerFeather) / featherSpan));
          const smooth: number = t * t * (3 - 2 * t);
          const blend: number = onMixLine ? Math.max(smooth, 0.85) : smooth;
          rgba[off] = clampInt(pr + (rimR - pr) * blend, 0, 255);
          rgba[off + 1] = clampInt(pg + (rimG - pg) * blend, 0, 255);
          rgba[off + 2] = clampInt(pb + (rimB - pb) * blend, 0, 255);
          rgba[off + 3] = 255;
        }
      }
    }
  }

  return {
    kind: 'filled_squircle',
    modified: true,
    rimR,
    rimG,
    rimB,
    radiusRatio: rCircle / halfR
  };
}
