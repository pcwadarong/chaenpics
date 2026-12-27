/**
 * 브라우저에서 한 번 보는 확인(docs/PHOTO_EDIT.md 4-3). Node 시험에는 WebGL과 브라우저의 색 공간 바꾸기가 없어서,
 * `npm run dev` 뒤 `/src/testing/photoEditCheck.html`을 열어 본다. 배포 빌드에는 들어가지 않는다(vite가 index.html만 묶는다).
 *
 * 1. 같은 그림과 편집을 WebGL 길과 자바스크립트 길로 그려 8비트로 몇 차이가 나는지
 * 2. 고정값의 "입힌 결과"를 WebGL 길로 그려 고정값과 몇 차이가 나는지
 * 3. 고정값의 Display P3 JPEG를 이 브라우저로 풀어 sRGB 기대값과, 표를 입힌 결과가 기대값과 몇 차이가 나는지
 * 4. 512px 한 장을 그리는 데 걸린 시간(받은 JPEG 풀기부터 JPEG로 쓰기까지)
 */
import fixtures from "../../../docs/fixtures/photo-edit-v1.json";
import { buildLut } from "../edit/color.ts";
import { type ColorValues, changesColor, type PhotoEdit, readEdit } from "../edit/photoEdit.ts";
import { type Pixels, renderPixels } from "../edit/pixels.ts";
import { createEditRenderer, createWebglPath, decodeSrgb, encodeJpeg } from "../edit/renderer.ts";

type Rgb = [number, number, number];
const plain: PhotoEdit = { turns: 0, flip: false, angle: 0, crop: { x: 0, y: 0, w: 1, h: 1 }, color: {} };
const gpu = createWebglPath();

function edit(json: unknown): PhotoEdit {
  const reading = readEdit(JSON.stringify(json));
  if (reading.kind !== "edited") throw new Error(JSON.stringify(json));
  return reading.edit;
}

/** 가로 세로 그러데이션과 비대칭 무늬. 돌리기와 반전이 틀리면 결과가 크게 달라진다. */
function pattern(width: number, height: number): Pixels {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const at = (y * width + x) * 4;
      const mark = x < width / 3 && y < height / 4 ? 255 : 0;
      data[at] = Math.round((x / (width - 1)) * 255);
      data[at + 1] = Math.round((y / (height - 1)) * 255);
      data[at + 2] = mark || (x * 7 + y * 13) % 256;
      data[at + 3] = 255;
    }
  }
  return { width, height, data };
}

function difference(a: Pixels, b: Pixels) {
  if (a.width !== b.width || a.height !== b.height)
    return { max: Number.POSITIVE_INFINITY, over2: -1, size: `${a.width}x${a.height} ≠ ${b.width}x${b.height}` };
  let max = 0;
  let over2 = 0;
  for (let i = 0; i < a.data.length; i++) {
    if (i % 4 === 3) continue;
    const d = Math.abs((a.data[i] as number) - (b.data[i] as number));
    max = Math.max(max, d);
    if (d > 2) over2++;
  }
  return { max, over2, size: `${a.width}x${a.height}` };
}

const lutOf = (e: PhotoEdit) => (changesColor(e) ? buildLut(e.color) : null);

function webglVsJs() {
  const source = pattern(96, 64);
  const edits: { name: string; edit: PhotoEdit }[] = [
    { name: "편집 없음(색만 0)", edit: plain },
    ...fixtures.geometry.map((g) => ({ name: `기하: ${g.name}`, edit: edit(g.edit) })),
    ...fixtures.color.map((c) => ({ name: `색: ${c.name}`, edit: { ...plain, color: c.color as ColorValues } })),
    {
      name: "기하와 색: 반전, 90도, 10도, 자르기, 여섯 값",
      edit: edit({ v: 1, turns: 1, flip: true, angle: 10, crop: { x: 0.1, y: 0.1, w: 0.5, h: 0.6 }, color: fixtures.color.at(-1)?.color }),
    },
  ];
  return edits.map(({ name, edit: e }) => {
    const lut = lutOf(e);
    const viaGl = gpu.render(source, e, lut);
    const viaJs = renderPixels(source, e, lut);
    return { name, ...(viaGl === null ? { max: null, over2: null, size: "WebGL 없음" } : difference(viaGl, viaJs)) };
  });
}

function appliedOnWebgl() {
  return fixtures.applied.map((fixture) => {
    const [width, height] = fixture.size as [number, number];
    const source = { width, height, data: new Uint8ClampedArray((fixture.pixels as Rgb[]).flatMap(([r, g, b]) => [r, g, b, 255])) };
    const e = { ...plain, color: fixture.color as ColorValues };
    const drawn = gpu.render(source, e, buildLut(e.color));
    const want = { width, height, data: new Uint8ClampedArray((fixture.output as Rgb[]).flatMap(([r, g, b]) => [r, g, b, 255])) };
    return { name: fixture.name, ...(drawn === null ? { max: null } : difference(drawn, want)) };
  });
}

async function p3() {
  const bytes = Uint8Array.from(atob(fixtures.p3.jpeg_base64), (c) => c.charCodeAt(0));
  const decoded = await decodeSrgb(new Blob([bytes], { type: "image/jpeg" }));
  const e = { ...plain, color: fixtures.p3.color as ColorValues };
  const lut = buildLut(e.color);
  const viaGl = gpu.render(decoded, e, lut);
  const viaJs = renderPixels(decoded, e, lut);
  const at = (pixels: Pixels | null, [x, y]: number[]): Rgb | null => {
    if (pixels === null) return null;
    const i = ((y as number) * pixels.width + (x as number)) * 4;
    return [pixels.data[i] as number, pixels.data[i + 1] as number, pixels.data[i + 2] as number];
  };
  const gap = (got: Rgb | null, want: number[]) =>
    got === null ? null : Math.max(...got.map((v, i) => Math.abs(v - (want[i] as number))));
  const blocks = fixtures.p3.blocks.map((block) => ({
    at: block.at,
    srgb: { got: at(decoded, block.at), want: block.srgb, gap: gap(at(decoded, block.at), block.srgb) },
    webgl: { got: at(viaGl, block.at), want: block.edited, gap: gap(at(viaGl, block.at), block.edited) },
    js: { got: at(viaJs, block.at), want: block.edited, gap: gap(at(viaJs, block.at), block.edited) },
  }));
  const max = (key: "srgb" | "webgl" | "js") => Math.max(...blocks.map((block) => block[key].gap ?? Number.POSITIVE_INFINITY));
  return { size: `${decoded.width}x${decoded.height}`, maxSrgb: max("srgb"), maxWebgl: max("webgl"), maxJs: max("js"), blocks };
}

async function timing() {
  const source = await encodeJpeg(pattern(512, 384));
  const e = edit({
    v: 1,
    turns: 1,
    angle: 7.5,
    crop: { x: 0.1, y: 0.05, w: 0.8, h: 0.9 },
    color: { brightness: 20, warmth: 30, shadows: 40 },
  });
  const renderer = createEditRenderer();
  await renderer.draw(source, e, () => true);
  const runs = 10;
  const started = performance.now();
  for (let i = 0; i < runs; i++) await renderer.draw(source, e, () => true);
  const full = (performance.now() - started) / runs;
  const decoded = await decodeSrgb(source);
  const lut = buildLut(e.color);
  let begin = performance.now();
  for (let i = 0; i < runs; i++) gpu.render(decoded, e, lut);
  const glOnly = (performance.now() - begin) / runs;
  begin = performance.now();
  for (let i = 0; i < runs; i++) renderPixels(decoded, e, lut);
  const jsOnly = (performance.now() - begin) / runs;
  return { runs, size: "512x384", fullMs: +full.toFixed(1), webglMs: +glOnly.toFixed(1), jsMs: +jsOnly.toFixed(1) };
}

async function run() {
  const result = {
    userAgent: navigator.userAgent,
    webgl: gpu.isAvailable(),
    webglVsJs: webglVsJs(),
    appliedOnWebgl: appliedOnWebgl(),
    p3: await p3(),
    timing: await timing(),
  };
  (window as unknown as { photoEditCheck: unknown }).photoEditCheck = result;
  const out = document.querySelector("#out");
  if (out !== null) out.textContent = JSON.stringify(result, null, 1);
  return result;
}

const done = run();
(window as unknown as { photoEditCheckDone: Promise<unknown> }).photoEditCheckDone = done;
