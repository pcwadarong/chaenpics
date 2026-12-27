/**
 * 색 보정(docs/PHOTO_EDIT.md 4-1, 4-1-1). 앱의 `PhotoColor`와 같은 식으로 33칸 표(3D LUT)를 만들고 입힌다.
 * 입력과 출력은 sRGB 감마 값 0~1이다. 애플 필터나 CSS 필터로 비슷하게 흉내 내지 않는다(소유자 결정: 앱과 똑같이).
 */
import type { ColorValues } from "./photoEdit.ts";

/** 칸 수. 칸 (i, j, k)의 입력은 (i/32, j/32, k/32)다. */
export const LUT_SIZE = 33;
const LAST = LUT_SIZE - 1;

const clamp = (x: number) => Math.min(Math.max(x, 0), 1);
const luma = (r: number, g: number, b: number) => 0.2126 * r + 0.7152 * g + 0.0722 * b;
function smoothstep(a: number, b: number, x: number) {
  const t = clamp((x - a) / (b - a));
  return t * t * (3 - 2 * t);
}

/** 100으로 나눈 -1~1의 값. */
function values(color: ColorValues) {
  const value = (key: keyof ColorValues) => (color[key] ?? 0) / 100;
  return {
    brightness: value("brightness"),
    contrast: value("contrast"),
    saturation: value("saturation"),
    highlights: value("highlights"),
    shadows: value("shadows"),
    warmth: value("warmth"),
  };
}

type Values = ReturnType<typeof values>;

/** 1~3단계(따뜻함, 밝기, 대비). 채널마다 따로다. `sign`은 r이 1, g가 0, b가 -1이다. */
function channel(v: Values, value: number, sign: number) {
  let c = clamp(value + 0.08 * v.warmth * sign);
  // 0과 1은 그대로다. 0의 거듭제곱은 지수가 0일 때 1이 되어 따로 막는다.
  if (c > 0) c = c ** (2 ** (-0.6 * v.brightness));
  return clamp(0.5 + (c - 0.5) * (1 + 0.6 * v.contrast));
}

/** 4~5단계(하이라이트와 그림자, 채도). 세 채널을 같이 본다. */
function finish(v: Values, r: number, g: number, b: number): [number, number, number] {
  const y = luma(r, g, b);
  const d = 0.25 * v.highlights * smoothstep(0.5, 1, y) + 0.25 * v.shadows * (1 - smoothstep(0, 0.5, y));
  const r2 = clamp(r + d);
  const g2 = clamp(g + d);
  const b2 = clamp(b + d);
  const y2 = luma(r2, g2, b2);
  const s = 1 + v.saturation;
  return [clamp(y2 + (r2 - y2) * s), clamp(y2 + (g2 - y2) * s), clamp(y2 + (b2 - y2) * s)];
}

/** 색 하나에 식을 입힌다. 시험이 고정값과 견주는 기준이다. */
export function applyColor(color: ColorValues, [r, g, b]: readonly [number, number, number]): [number, number, number] {
  const v = values(color);
  return finish(v, channel(v, r, 1), channel(v, g, 0), channel(v, b, -1));
}

/**
 * 표. RGBA float, r이 가장 빨리 바뀌고 그다음 g, b다. 칸 (i, j, k)는 `((k × 33 + j) × 33 + i) × 4`번째 값부터다.
 * 1~3단계는 채널마다 따로라 33개씩만 계산하고 칸마다 4~5단계만 한다(앱과 같다). 결과는 칸마다 식을 다 하는 것과 같다.
 */
export function buildLut(color: ColorValues): Float32Array {
  const v = values(color);
  const steps = Array.from({ length: LUT_SIZE }, (_, i) => i / LAST);
  const reds = steps.map((step) => channel(v, step, 1));
  const greens = steps.map((step) => channel(v, step, 0));
  const blues = steps.map((step) => channel(v, step, -1));
  const data = new Float32Array(LUT_SIZE ** 3 * 4);
  let at = 0;
  for (let k = 0; k < LUT_SIZE; k++) {
    for (let j = 0; j < LUT_SIZE; j++) {
      for (let i = 0; i < LUT_SIZE; i++) {
        const [r, g, b] = finish(v, reds[i] as number, greens[j] as number, blues[k] as number);
        data[at] = r;
        data[at + 1] = g;
        data[at + 2] = b;
        data[at + 3] = 1;
        at += 4;
      }
    }
  }
  return data;
}

/** 칸과 칸 사이의 무게. 1이면 마지막 칸에 그대로 붙는다. */
function cell(c: number): [number, number] {
  const x = clamp(c) * LAST;
  const index = Math.min(Math.floor(x), LAST - 1);
  return [index, x - index];
}

/** 표를 삼선형으로 읽는다(WebGL 3D 텍스처의 `LINEAR`와 앱의 `CIColorCubeWithColorSpace`와 같은 읽기). `out`에 써서 픽셀마다 배열을 만들지 않는다. */
export function sampleLut(lut: Float32Array, r: number, g: number, b: number, out: Float64Array) {
  const [i, fr] = cell(r);
  const [j, fg] = cell(g);
  const [k, fb] = cell(b);
  for (let channelIndex = 0; channelIndex < 3; channelIndex++) {
    const at = (di: number, dj: number, dk: number) =>
      lut[(((k + dk) * LUT_SIZE + (j + dj)) * LUT_SIZE + (i + di)) * 4 + channelIndex] as number;
    const c00 = at(0, 0, 0) + (at(1, 0, 0) - at(0, 0, 0)) * fr;
    const c10 = at(0, 1, 0) + (at(1, 1, 0) - at(0, 1, 0)) * fr;
    const c01 = at(0, 0, 1) + (at(1, 0, 1) - at(0, 0, 1)) * fr;
    const c11 = at(0, 1, 1) + (at(1, 1, 1) - at(0, 1, 1)) * fr;
    const c0 = c00 + (c10 - c00) * fg;
    const c1 = c01 + (c11 - c01) * fg;
    out[channelIndex] = c0 + (c1 - c0) * fb;
  }
}

/** 8비트로(4-1-1): 반올림, .5는 위로. */
export const toByte = (c: number) => Math.floor(clamp(c) * 255 + 0.5);
