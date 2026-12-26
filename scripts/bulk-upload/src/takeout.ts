/**
 * 구글 테이크아웃이 사진 옆에 두는 JSON에서 찍은 때와 위치를 읽는다(설계 7절). JSON의 파일 이름은 `IMG.jpg.json`,
 * `IMG.jpg.supplemental-metadata.json`, 길면 잘림, `IMG(1).jpg` ↔ `IMG.jpg(1).json`처럼 어긋나서 이름으로 맞추지 않고
 * 안의 `title`(원래 파일 이름)로 같은 폴더의 파일과 맞춘다. 같은 `title`의 JSON이 여럿인데 값이 다르면 어느 것인지 몰라 쓰지 않는다.
 */
import type { PathApi } from "./paths.ts";
import type { Source } from "./source.ts";

export type Takeout = {
  /** 초. */
  takenSeconds: number | null;
  /** 0,0은 구글이 위치가 없을 때 쓰는 값이라 없음으로 본다. */
  location: { lat: number; lng: number } | null;
};

export type TakeoutIndex = {
  /** 맞춘 파일 경로 → 그 파일의 값. */
  matched: Map<string, Takeout>;
  /** 같은 `title`의 JSON이 여럿이고 값이 달라 쓰지 않은 파일 경로. */
  ambiguous: string[];
  /** 읽은 JSON 가운데 테이크아웃 모양(`title`과 날짜나 위치)인 것의 수. */
  takeoutFiles: number;
};

/** 테이크아웃 JSON은 몇 KB다. 큰 JSON은 테이크아웃 것이 아니라 읽지 않는다. */
const MAX_JSON_BYTES = 1024 * 1024;

function location(value: unknown): Takeout["location"] {
  if (typeof value !== "object" || value === null) return null;
  const { latitude, longitude } = value as { latitude?: unknown; longitude?: unknown };
  if (typeof latitude !== "number" || typeof longitude !== "number") return null;
  if (!Number.isFinite(latitude) || !Number.isFinite(longitude) || Math.abs(latitude) > 90 || Math.abs(longitude) > 180) return null;
  if (latitude === 0 && longitude === 0) return null;
  return { lat: latitude, lng: longitude };
}

/** 테이크아웃 JSON 한 개. 모양이 다르면 `null`. */
export function parseTakeout(text: string): { title: string; value: Takeout } | null {
  let json: unknown;
  try {
    json = JSON.parse(text);
  } catch {
    return null;
  }
  if (typeof json !== "object" || json === null) return null;
  const { title, photoTakenTime, geoData, geoDataExif } = json as Record<string, unknown>;
  if (typeof title !== "string" || title === "") return null;
  const raw = (photoTakenTime as { timestamp?: unknown } | undefined)?.timestamp;
  const seconds = typeof raw === "string" && /^\d+$/.test(raw) ? Number(raw) : typeof raw === "number" && Number.isInteger(raw) ? raw : null;
  const value = { takenSeconds: seconds !== null && seconds > 0 ? seconds : null, location: location(geoData) ?? location(geoDataExif) };
  if (value.takenSeconds === null && value.location === null) return null;
  return { title, value };
}

const key = (name: string) => name.normalize("NFC").toLowerCase();
const same = (a: Takeout, b: Takeout) =>
  a.takenSeconds === b.takenSeconds && a.location?.lat === b.location?.lat && a.location?.lng === b.location?.lng;

/**
 * `jsonFiles`의 JSON을 읽어 같은 폴더의 `mediaFiles`와 맞춘다. 윈도우는 대소문자만 다른 두 이름을 한 폴더에 둘 수 없어서
 * 대소문자를 가리지 않고 견준다. 한 `title`에 맞는 파일이 둘 이상(자모가 풀린 이름과 붙은 이름)이어도 분명하지 않다.
 */
export async function indexTakeout(p: PathApi, source: Source, jsonFiles: readonly string[], mediaFiles: readonly string[]): Promise<TakeoutIndex> {
  const byFolder = new Map<string, Map<string, Takeout[]>>();
  let takeoutFiles = 0;
  for (const file of jsonFiles) {
    try {
      if ((await source.stat(file)).size > MAX_JSON_BYTES) continue;
      const chunks: Uint8Array[] = [];
      await source.read(file, (chunk) => chunks.push(chunk.slice()));
      const parsed = parseTakeout(Buffer.concat(chunks).toString("utf8"));
      if (parsed === null) continue;
      takeoutFiles++;
      const titles = byFolder.get(p.dirname(file)) ?? new Map<string, Takeout[]>();
      titles.set(key(parsed.title), [...(titles.get(key(parsed.title)) ?? []), parsed.value]);
      byFolder.set(p.dirname(file), titles);
    } catch {
      // 읽지 못한 JSON은 없는 것과 같다. 사진은 파일 안의 정보나 다음 순서로 날짜를 정한다.
    }
  }

  const matched = new Map<string, Takeout>();
  const ambiguous: string[] = [];
  const mediaByKey = new Map<string, string[]>();
  for (const file of mediaFiles) {
    const folderKey = `${p.dirname(file)}\u0000${key(p.basename(file))}`;
    mediaByKey.set(folderKey, [...(mediaByKey.get(folderKey) ?? []), file]);
  }
  for (const file of mediaFiles) {
    const candidates = byFolder.get(p.dirname(file))?.get(key(p.basename(file)));
    if (candidates === undefined) continue;
    const sameName = mediaByKey.get(`${p.dirname(file)}\u0000${key(p.basename(file))}`)!;
    if (sameName.length > 1 || candidates.some((candidate) => !same(candidate, candidates[0]!))) ambiguous.push(file);
    else matched.set(file, candidates[0]!);
  }
  return { matched, ambiguous, takeoutFiles };
}
