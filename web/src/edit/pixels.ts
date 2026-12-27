/**
 * 자바스크립트 길(docs/PHOTO_EDIT.md 4-2). WebGL2가 없거나 실패하면 이 길로 같은 그림을 그린다.
 * WebGL 길과 같은 읽기를 한다: 나올 픽셀의 가운데를 원본으로 옮겨 이웃 네 픽셀을 선형으로 섞고(가장자리는 늘여 읽음),
 * 색 보정이 있으면 표를 삼선형으로 읽는다. Node 시험에는 WebGL이 없어서 web 시험의 기준도 이 길이다.
 */
import { sampleLut, toByte } from "./color.ts";
import { type Affine, backTransform, outputPixels, type PhotoEdit, type Size } from "./photoEdit.ts";

/** `ImageData`와 같은 모양. RGBA 8비트, 위 줄부터. */
export type Pixels = { width: number; height: number; data: Uint8ClampedArray };

/** 편집을 입힌 픽셀. 크기는 `outputPixels`다. `lut`이 `null`이면 색은 그대로다. */
export function renderPixels(source: Pixels, edit: PhotoEdit, lut: Float32Array | null): Pixels {
  const size: Size = { width: source.width, height: source.height };
  const pixels = outputPixels(edit, size);
  const back = backTransform(edit, size, pixels);
  return drawPixels(source, back, pixels, lut);
}

/** `back`(나올 픽셀 자리 → 원본 픽셀 자리)으로 그린다. 픽셀 자리는 왼쪽 위가 (0, 0)이고 픽셀 가운데가 0.5다. */
export function drawPixels(source: Pixels, back: Affine, pixels: Size, lut: Float32Array | null): Pixels {
  const { width, height } = pixels;
  const data = new Uint8ClampedArray(width * height * 4);
  const rgb = new Float64Array(3);
  const mixed = new Float64Array(3);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const px = x + 0.5;
      const py = y + 0.5;
      bilinear(source, back.a * px + back.c * py + back.tx, back.b * px + back.d * py + back.ty, rgb);
      if (lut !== null) {
        sampleLut(lut, rgb[0] as number, rgb[1] as number, rgb[2] as number, mixed);
        rgb.set(mixed);
      }
      const at = (y * width + x) * 4;
      data[at] = toByte(rgb[0] as number);
      data[at + 1] = toByte(rgb[1] as number);
      data[at + 2] = toByte(rgb[2] as number);
      data[at + 3] = 255;
    }
  }
  return { width, height, data };
}

/** 원본의 (u, v)를 0~1의 색으로. 텍스처의 `LINEAR`, `CLAMP_TO_EDGE`와 같다. */
function bilinear(source: Pixels, u: number, v: number, out: Float64Array) {
  const fx = u - 0.5;
  const fy = v - 0.5;
  const x0 = Math.floor(fx);
  const y0 = Math.floor(fy);
  const tx = fx - x0;
  const ty = fy - y0;
  const cx = (x: number) => Math.min(Math.max(x, 0), source.width - 1);
  const cy = (y: number) => Math.min(Math.max(y, 0), source.height - 1);
  const left = cx(x0);
  const right = cx(x0 + 1);
  const top = cy(y0);
  const bottom = cy(y0 + 1);
  const { data, width } = source;
  for (let c = 0; c < 3; c++) {
    const a = data[(top * width + left) * 4 + c] as number;
    const b = data[(top * width + right) * 4 + c] as number;
    const d = data[(bottom * width + left) * 4 + c] as number;
    const e = data[(bottom * width + right) * 4 + c] as number;
    const upper = a + (b - a) * tx;
    const lower = d + (e - d) * tx;
    out[c] = (upper + (lower - upper) * ty) / 255;
  }
}
