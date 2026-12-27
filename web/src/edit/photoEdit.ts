/**
 * `photos.edit_json`을 풀고, 돌리기, 반전, 각도, 자르기의 식(docs/PHOTO_EDIT.md 1-2, 1-4)을 계산한다.
 * 앱의 `PhotoEdit.read(_:)`, `transform(for:)`과 같은 식이다. 웹은 편집을 쓰지 않아 정규화한 글자를 만들지 않고 읽기만 한다.
 */

export const COLOR_KEYS = ["brightness", "contrast", "saturation", "highlights", "shadows", "warmth"] as const;
export type ColorKey = (typeof COLOR_KEYS)[number];
/** 0이 아닌 색 값만 있다. */
export type ColorValues = Partial<Record<ColorKey, number>>;

export type Crop = { x: number; y: number; w: number; h: number };

export type PhotoEdit = {
  /** 화면 시계 방향 90도 몇 번(0~3). */
  turns: number;
  flip: boolean;
  /** 도. 화면 시계 방향이 +다. */
  angle: number;
  crop: Crop;
  color: ColorValues;
  /** 동영상의 남길 구간(ms). 웹은 재생하지 않고 길이 표시에만 쓴다. */
  trim?: { startMs: number; endMs: number };
};

/** 편집이 없음, 그릴 줄 아는 편집, 모르는 버전이거나 풀리지 않는 값(그 사진만 원본으로 보인다, 1-6). */
export type EditReading = { kind: "original" } | { kind: "edited"; edit: PhotoEdit } | { kind: "unreadable" };

export const EDIT_VERSION = 1;
const WHOLE: Crop = { x: 0, y: 0, w: 1, h: 1 };
const ROOT_KEYS = new Set(["v", "turns", "flip", "angle", "crop", "color", "trim"]);

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);
const isNumber = (value: unknown): value is number => typeof value === "number" && Number.isFinite(value);
const isInteger = (value: unknown): value is number => isNumber(value) && Number.isInteger(value);
const hasOnly = (object: Record<string, unknown>, keys: readonly string[]) => Object.keys(object).every((key) => keys.includes(key));

/**
 * 서버가 준 글자를 푼다. 서버의 검사(1-2 표)와 같은 범위를 보고, 하나라도 어긋나거나 모르는 키가 있으면 `unreadable`이다.
 * 모르는 키가 그림을 바꾸는 값일 수 있어서 아는 것만 입혀 그리지 않는다.
 */
export function readEdit(json: string | null | undefined): EditReading {
  if (json === null || json === undefined) return { kind: "original" };
  let root: unknown;
  try {
    root = JSON.parse(json);
  } catch {
    return { kind: "unreadable" };
  }
  if (!isObject(root) || root.v !== EDIT_VERSION || !hasOnly(root, [...ROOT_KEYS])) return { kind: "unreadable" };
  const edit: PhotoEdit = { turns: 0, flip: false, angle: 0, crop: WHOLE, color: {} };
  if ("turns" in root) {
    if (!isInteger(root.turns) || root.turns < 0 || root.turns > 3) return { kind: "unreadable" };
    edit.turns = root.turns;
  }
  if ("flip" in root) {
    if (typeof root.flip !== "boolean") return { kind: "unreadable" };
    edit.flip = root.flip;
  }
  if ("angle" in root) {
    if (!isNumber(root.angle) || Math.abs(root.angle) > 45) return { kind: "unreadable" };
    edit.angle = root.angle;
  }
  if ("crop" in root) {
    const crop = readCrop(root.crop);
    if (crop === null) return { kind: "unreadable" };
    edit.crop = crop;
  }
  if ("color" in root) {
    const color = root.color;
    if (!isObject(color) || !hasOnly(color, COLOR_KEYS)) return { kind: "unreadable" };
    for (const key of COLOR_KEYS) {
      if (!(key in color)) continue;
      const amount = color[key];
      if (!isInteger(amount) || Math.abs(amount) > 100) return { kind: "unreadable" };
      if (amount !== 0) edit.color[key] = amount;
    }
  }
  if ("trim" in root) {
    // 웹은 동영상의 길이를 다루지 않지만, 깨진 값이면 앱처럼 그 사진만 원본으로 본다.
    const trim = root.trim;
    if (!isObject(trim) || !hasOnly(trim, ["start_ms", "end_ms"]) || !isInteger(trim.start_ms) || !isInteger(trim.end_ms)) {
      return { kind: "unreadable" };
    }
    if (trim.start_ms < 0 || trim.end_ms - trim.start_ms < 1000) return { kind: "unreadable" };
    edit.trim = { startMs: trim.start_ms, endMs: trim.end_ms };
  }
  return { kind: "edited", edit };
}

function readCrop(value: unknown): Crop | null {
  if (!isObject(value) || Object.keys(value).length !== 4 || !hasOnly(value, ["x", "y", "w", "h"])) return null;
  const { x, y, w, h } = value;
  if (!isNumber(x) || !isNumber(y) || !isNumber(w) || !isNumber(h)) return null;
  const inUnit = (n: number) => n >= 0 && n <= 1;
  // 서버와 같은 여유(1-3의 1단계). 정규화한 값이라 실제로는 1을 넘지 않는다.
  const slack = 0.000001;
  if (![x, y, w, h].every(inUnit) || w <= 0 || h <= 0 || x + w > 1 + slack || y + h > 1 + slack) return null;
  return { x, y, w, h };
}

export const changesGeometry = (edit: PhotoEdit) =>
  edit.turns !== 0 || edit.flip || edit.angle !== 0 || edit.crop.x !== 0 || edit.crop.y !== 0 || edit.crop.w !== 1 || edit.crop.h !== 1;
export const changesColor = (edit: PhotoEdit) => Object.values(edit.color).some((value) => value !== 0);

/**
 * 그려야 하는 편집. 편집이 없거나, 모르는 편집이거나, 그림을 바꾸지 않는 편집(길이만 바꿈)이면 `null`이고
 * 쓰는 쪽은 지금처럼 원본 썸네일을 그대로 쓴다.
 */
export function drawnEdit(json: string | null | undefined): PhotoEdit | null {
  const reading = readEdit(json);
  if (reading.kind !== "edited") return null;
  return changesGeometry(reading.edit) || changesColor(reading.edit) ? reading.edit : null;
}

/**
 * 그리드 배지와 보기의 "길이"에 보일 길이. 길이를 줄인 동영상은 줄인 길이이고, 편집이 없거나 읽을 수 없으면 원본 길이다.
 * 앱도 같은 규칙이다(docs/PHOTO_EDIT.md 조각 8).
 */
export function shownDurationMs(photo: { duration_ms: number | null; edit_json?: string | null }): number | null {
  if (photo.duration_ms === null) return null;
  const reading = readEdit(photo.edit_json);
  if (reading.kind !== "edited" || reading.edit.trim === undefined) return photo.duration_ms;
  return reading.edit.trim.endMs - reading.edit.trim.startMs;
}

// MARK: 기하 (1-4)

export type Size = { width: number; height: number };
export type Point = { x: number; y: number };

/** 화면 좌표(y가 아래)의 아핀 변환. `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty`. 앱의 `CGAffineTransform`과 같은 꼴이다. */
export type Affine = { a: number; b: number; c: number; d: number; tx: number; ty: number };

const IDENTITY: Affine = { a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0 };

/** `first`를 하고 `then`을 한다(`CGAffineTransform.concatenating`). */
export function concat(first: Affine, then: Affine): Affine {
  return {
    a: first.a * then.a + first.b * then.c,
    b: first.a * then.b + first.b * then.d,
    c: first.c * then.a + first.d * then.c,
    d: first.c * then.b + first.d * then.d,
    tx: first.tx * then.a + first.ty * then.c + then.tx,
    ty: first.tx * then.b + first.ty * then.d + then.ty,
  };
}

export function invert(t: Affine): Affine {
  const det = t.a * t.d - t.b * t.c;
  return {
    a: t.d / det,
    b: -t.b / det,
    c: -t.c / det,
    d: t.a / det,
    tx: (t.c * t.ty - t.d * t.tx) / det,
    ty: (t.b * t.tx - t.a * t.ty) / det,
  };
}

export const applyTo = (t: Affine, p: Point): Point => ({ x: t.a * p.x + t.c * p.y + t.tx, y: t.b * p.x + t.d * p.y + t.ty });

const translate = (x: number, y: number): Affine => ({ ...IDENTITY, tx: x, ty: y });

/** ② 90도를 돌린 뒤의 크기(W2×H2). ③의 틀도 이 크기다. */
export const turnedSize = (edit: PhotoEdit, size: Size): Size => (edit.turns % 2 === 1 ? { width: size.height, height: size.width } : size);

/** ③에서 틀에 빈 귀퉁이가 없게 그림을 키우는 배율 `s`. */
export function angleScale(edit: PhotoEdit, frame: Size): number {
  if (frame.width <= 0 || frame.height <= 0) return 1;
  const theta = (Math.abs(edit.angle) * Math.PI) / 180;
  return Math.cos(theta) + Math.sin(theta) * Math.max(frame.width / frame.height, frame.height / frame.width);
}

/** ④까지 마친 그림의 크기. `size`와 같은 단위다. */
export function croppedSize(edit: PhotoEdit, size: Size): Size {
  const frame = turnedSize(edit, size);
  return { width: edit.crop.w * frame.width, height: edit.crop.h * frame.height };
}

/** 나올 그림의 픽셀 크기. 앱의 `outputPixels(of:)`처럼 반올림하고 1보다 작지 않다. */
export function outputPixels(edit: PhotoEdit, size: Size): Size {
  const output = croppedSize(edit, size);
  return { width: Math.max(1, Math.round(output.width)), height: Math.max(1, Math.round(output.height)) };
}

/**
 * 방향을 적용한 원본의 점을 편집한 그림의 점으로 옮긴다. 화면 좌표(왼쪽 위 원점, y는 아래로)라
 * 화면 시계 방향 `angle`을 부호 그대로 쓴다(1-4의 함정: Core Image만 부호가 바뀐다).
 */
export function editTransform(edit: PhotoEdit, size: Size): Affine {
  let t = IDENTITY;
  // ① 좌우 반전: (x, y) → (W0 - x, y)
  if (edit.flip) t = concat(t, { a: -1, b: 0, c: 0, d: 1, tx: size.width, ty: 0 });
  // ② 90도 한 번: W×H의 (x, y) → H×W의 (H - y, x)
  let current = size;
  for (let turn = 0; turn < edit.turns; turn++) {
    t = concat(t, { a: 0, b: 1, c: -1, d: 0, tx: current.height, ty: 0 });
    current = { width: current.height, height: current.width };
  }
  // ③ 틀 가운데 C를 중심으로 돌리고 s배 키운다: p = C + s·R(θ)·(q - C)
  if (edit.angle !== 0) {
    const s = angleScale(edit, current);
    const theta = (edit.angle * Math.PI) / 180;
    const cos = Math.cos(theta);
    const sin = Math.sin(theta);
    t = concat(t, translate(-current.width / 2, -current.height / 2));
    t = concat(t, { a: cos * s, b: sin * s, c: -sin * s, d: cos * s, tx: 0, ty: 0 });
    t = concat(t, translate(current.width / 2, current.height / 2));
  }
  // ④ 자르기: 틀의 (x·W2, y·H2)가 새 원점이다.
  return concat(t, translate(-edit.crop.x * current.width, -edit.crop.y * current.height));
}

/** 편집한 그림의 네 꼭짓점이 원본의 어디인지. 왼쪽 위부터 시계 방향이다. */
export function corners(edit: PhotoEdit, size: Size): Point[] {
  const output = croppedSize(edit, size);
  const back = invert(editTransform(edit, size));
  return [
    { x: 0, y: 0 },
    { x: output.width, y: 0 },
    { x: output.width, y: output.height },
    { x: 0, y: output.height },
  ].map((point) => applyTo(back, point));
}

/**
 * 나올 그림의 픽셀 자리(`pixels` 크기)에서 원본 픽셀 자리로 가는 변환. 그리는 두 길(WebGL, 자바스크립트)이 같이 쓴다.
 * 반올림한 `pixels`에 맞추느라 1픽셀이 안 되게 늘거나 준다(앱의 `applied(to:pixels:)`의 `fit`과 같다).
 */
export function backTransform(edit: PhotoEdit, size: Size, pixels: Size): Affine {
  const output = croppedSize(edit, size);
  const unfit: Affine = { a: output.width / pixels.width, b: 0, c: 0, d: output.height / pixels.height, tx: 0, ty: 0 };
  return concat(unfit, invert(editTransform(edit, size)));
}
