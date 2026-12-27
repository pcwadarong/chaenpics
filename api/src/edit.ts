import { z } from "zod";
import { ApiError } from "./errors.ts";

/**
 * 사진 편집(`photos.edit_json`)의 검사와 정규화. 규칙은 docs/PHOTO_EDIT.md 1-2, 1-3이고 예시는 docs/fixtures/photo-edit-v1.json이다.
 * 같은 편집은 늘 같은 글자여야 한다. 409 비교, 되돌리기(`UNDO_STATUS`), 앱과 웹의 캐시 이름이 모두 글자로 견준다.
 */

/** 글자에 적는 순서도 이 순서다. */
const COLORS = ["brightness", "contrast", "saturation", "highlights", "shadows", "warmth"] as const;

/** 합에 두는 여유. 앱이 0.3 + 0.7처럼 부동소수로 더한 값이 1을 조금 넘어도 받는다. */
const SUM_SLACK = 0.000001;

const fraction = z.number().min(0).max(1);

const editSchema = z.strictObject({
  v: z.literal(1),
  turns: z.int().min(0).max(3).optional(),
  flip: z.boolean().optional(),
  angle: z.number().min(-45).max(45).optional(),
  crop: z
    .strictObject({ x: fraction, y: fraction, w: fraction, h: fraction })
    .refine(({ w, h }) => w > 0 && h > 0, "자르기의 너비와 높이는 0보다 커야 한다")
    .refine(({ x, y, w, h }) => x + w <= 1 + SUM_SLACK && y + h <= 1 + SUM_SLACK, "자르기가 사진 밖으로 나간다")
    .optional(),
  color: z.strictObject(Object.fromEntries(COLORS.map((key) => [key, z.int().min(-100).max(100).optional()]))).optional(),
  trim: z
    .strictObject({ start_ms: z.int().nonnegative(), end_ms: z.int() })
    .refine(({ start_ms, end_ms }) => end_ms - start_ms >= 1_000, "남길 길이는 1,000ms 이상이어야 한다")
    .optional(),
});

/**
 * 단위의 몇 배인지 정수로. `abs(x) / 단위`는 부동소수 나눗셈 한 번이다. 앱(Swift)도 같은 식이라 같은 값이 나온다.
 * .5는 0에서 멀어지게 올리고, -0은 0으로 맞춘다.
 */
function toUnits(value: number, unit: number): number {
  const units = Math.sign(value) * Math.floor(Math.abs(value) / unit + 0.5);
  return units === 0 ? 0 : units;
}

/** 정수에서 바로 글자로 쓴다. 부동소수를 글자로 바꾸면 `0.30000000000000004`처럼 나올 수 있다. 예: 800, 4자리 → `0.08` */
function decimal(units: number, digits: number): string {
  const scale = 10 ** digits;
  const abs = Math.abs(units);
  const fractionDigits = String(abs % scale).padStart(digits, "0").replace(/0+$/, "");
  return `${units < 0 ? "-" : ""}${Math.floor(abs / scale)}${fractionDigits === "" ? "" : `.${fractionDigits}`}`;
}

const object = (entries: [string, string][]) => `{${entries.map(([key, value]) => `"${key}":${value}`).join(",")}}`;

/** 동영상에는 없는 값(각도, 색)을 쓰는지와 남길 구간. 사진인지 동영상인지는 DB의 `kind`로 나눠서 여기서는 보지 않는다. */
export type Edit = { json: string | null; photoOnly: boolean; trim: { start_ms: number; end_ms: number } | undefined };

/** 정규화한 글자. 기본값만 남으면 null이다. 규칙을 어기면 400 `edit_invalid`다. */
export function normalizeEdit(text: string, photoId: string): Edit {
  const invalid = (issues: { path: string; message: string }[]) => new ApiError(400, "edit_invalid", { photo_ids: [photoId], issues });
  let raw: unknown;
  try {
    raw = JSON.parse(text);
  } catch {
    throw invalid([{ path: "", message: "JSON이 아니다" }]);
  }
  const parsed = editSchema.safeParse(raw);
  if (!parsed.success) throw invalid(parsed.error.issues.map(({ path, message }) => ({ path: path.join("."), message })));
  const { turns = 0, flip = false, angle = 0, crop, color = {}, trim } = parsed.data;

  const entries: [string, string][] = [];
  if (turns !== 0) entries.push(["turns", String(turns)]);
  if (flip) entries.push(["flip", "true"]);
  const angleUnits = toUnits(angle, 0.1);
  if (angleUnits !== 0) entries.push(["angle", decimal(angleUnits, 1)]);
  if (crop !== undefined) {
    const [x, y] = [toUnits(crop.x, 0.0001), toUnits(crop.y, 0.0001)];
    // 반올림한 합이 사진을 넘으면 끝에 맞춘다. 원래 값은 여유 안이었다.
    const w = Math.min(toUnits(crop.w, 0.0001), 10_000 - x);
    const h = Math.min(toUnits(crop.h, 0.0001), 10_000 - y);
    if (w <= 0 || h <= 0) throw invalid([{ path: "crop", message: "자르기의 너비나 높이가 0이 된다" }]);
    if (x !== 0 || y !== 0 || w !== 10_000 || h !== 10_000) {
      entries.push(["crop", object(Object.entries({ x, y, w, h }).map(([key, units]) => [key, decimal(units, 4)]))]);
    }
  }
  const colors = COLORS.flatMap((key): [string, string][] => (color[key] ? [[key, String(color[key])]] : []));
  if (colors.length > 0) entries.push(["color", object(colors)]);
  if (trim !== undefined) entries.push(["trim", object([["start_ms", String(trim.start_ms)], ["end_ms", String(trim.end_ms)]])]);

  return {
    json: entries.length === 0 ? null : object([["v", "1"], ...entries]),
    photoOnly: angleUnits !== 0 || colors.length > 0,
    trim,
  };
}

/** 편집에서 동영상으로 다루는 종류. 나머지(라이브를 끈 사진 포함)는 사진이다. */
const VIDEO_KINDS = ["video", "screen_recording"];

/** 사진에 `trim`이 있거나, 동영상에 각도나 색이 있으면 400이다. 요청에 적힌 종류가 아니라 DB의 `kind`로 나눈다. */
export function assertEditFits(edit: Edit, photo: { id: string; kind: string | number | null }): void {
  const video = VIDEO_KINDS.includes(String(photo.kind));
  const wrong = video ? (edit.photoOnly ? "동영상에는 각도와 색을 쓸 수 없다" : null) : edit.trim !== undefined ? "사진에는 길이를 쓸 수 없다" : null;
  if (wrong !== null) throw new ApiError(400, "edit_invalid", { photo_ids: [photo.id], issues: [{ path: "", message: wrong }] });
}

/**
 * 편집을 바꾸는 사진마다 쓰는 트랜잭션 안에서 보는 조건(`changes.ts`의 `Guard`).
 * 지금 값이 앱이 편집 화면을 열 때 본 값(`if_edit_json`)이어야 하고, 남길 구간이 영상 길이 안이어야 한다.
 * 미리 읽어서 견주면 두 기기가 함께 통과해 뒤에 온 쪽이 덮는다.
 */
export type EditCheck = { id: string; if_edit_json: string | null; trim_end_ms: number | null };

export const editsMatch = (checks: string) => `NOT EXISTS (
  SELECT 1 FROM json_each(${checks}) e JOIN photos q ON q.id = (e.value ->> 'id')
  WHERE q.edit_json IS NOT (e.value ->> 'if_edit_json')
    OR ((e.value ->> 'trim_end_ms') IS NOT NULL AND (q.duration_ms IS NULL OR (e.value ->> 'trim_end_ms') > q.duration_ms)))`;

/**
 * 조건에 막혀 아무것도 쓰지 않았을 때 왜 막혔는지 알린다. 다시 읽은 값이 그 사이에 맞게 돌아왔어도 409다.
 * 200으로 답하면 앱은 저장된 줄 안다.
 */
export async function explainEditBlocked(db: D1Database, checks: EditCheck[]): Promise<never> {
  const { results } = await db
    .prepare("SELECT id, edit_json, duration_ms FROM photos WHERE id IN (SELECT value FROM json_each(?))")
    .bind(JSON.stringify(checks.map(({ id }) => id)))
    .all<{ id: string; edit_json: string | null; duration_ms: number | null }>();
  const now = new Map(results.map((row) => [row.id, row]));
  const tooLong = checks.filter(({ id, trim_end_ms }) => {
    const duration = now.get(id)?.duration_ms ?? null;
    return trim_end_ms !== null && (duration === null || trim_end_ms > duration);
  });
  if (tooLong.length > 0) {
    throw new ApiError(409, "trim_out_of_range", {
      photos: tooLong.map(({ id }) => ({ id, duration_ms: now.get(id)?.duration_ms ?? null })),
    });
  }
  const changed = checks.filter(({ id, if_edit_json }) => now.get(id)?.edit_json !== if_edit_json);
  throw new ApiError(409, "edit_conflict", {
    photos: (changed.length > 0 ? changed : checks).map(({ id }) => ({ id, edit_json: now.get(id)?.edit_json ?? null })),
  });
}
