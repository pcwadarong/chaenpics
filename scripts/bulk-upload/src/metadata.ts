/**
 * 계획의 올릴 파일마다 앱과 같은 사진 기록(`POST /photos`의 값)을 만든다. 서버에 닿지 않고 원본은 읽기만 한다.
 *
 *   계획(plan.ts) ─→ exiftool로 내용마다 한 번 읽기 ─→ 테이크아웃 JSON 맞추기 ─→ 라이브, RAW 짝 ─→ 영상은 ffprobe ─→ 기록
 *
 * 앱의 `UploadQueue.newPhoto`, `rawPhoto`와 같은 규칙을 따른다. 다른 점은 파일에 없는 값(사진 앱의 날짜, 위치, 종류)을
 * 정하는 순서뿐이고, 어디서 정했는지(`takenAtSource`, `tzSource`, `locationSource`)를 남겨 보고에 센다.
 *
 * 같은 내용(SHA-256)은 한 번만 읽는다. 날짜를 파일 이름, 테이크아웃 JSON, 수정 시각에서 정할 때만 그 파일의 자리를 본다.
 */
import { createHash } from "node:crypto";
import { BinaryField, ExifDate, ExifDateTime, ExifTime } from "exiftool-vendored";
import type { ExifReader, Tags } from "./exiftool.ts";
import type { Probe, VideoInfo } from "./ffprobe.ts";
import { uploadName as webUploadName } from "../../../web/src/upload/sniff.ts";
import { findPairs, isPairAnchor, isPairPartner, type PairCandidate, stemKey } from "./pairs.ts";
import type { PathApi } from "./paths.ts";
import type { AppFolder, AppPath, Outcome, Plan, PlannedFile } from "./plan.ts";
import type { Source } from "./source.ts";
import { chooseTakenAt, type TakenAtSource, type TzSource } from "./takenAt.ts";
import { indexTakeout } from "./takeout.ts";

/** `POST /photos`에 보낼 값 가운데 파일에서 정하는 것. 폴더, 즐겨찾기, 필름 칸은 올릴 때 채운다. */
export type PhotoFields = {
  file_name: string;
  mime: string;
  bytes: number;
  sha256: string;
  md5: string;
  width: number;
  height: number;
  duration_ms: number | null;
  kind: "photo" | "video" | "live" | "screenshot" | "screen_recording";
  taken_at_original: string;
  tz_offset: number;
  lat: number | null;
  lng: number | null;
  exif_json: string | null;
  source: "photo_library";
  /** 묶음만 `pc:{묶음 번호}`. 서버는 묶음 번호가 있으면 이 값도 있어야 받는다(소유자 결정 2026-12-26, RAW 짝은 묶는다). */
  source_asset_id: string | null;
  live_video?: { sha256: string; bytes: number; md5: string };
  bundle_id?: string;
};

export type Meta = {
  fields: PhotoFields;
  takenAtSource: TakenAtSource;
  tzSource: TzSource;
  locationSource: "file" | "takeout" | null;
  /** 라이브 포토면 붙은 영상 파일. */
  livePath?: string;
  /** RAW 짝이면 상대 파일. RAW 쪽은 찍은 때, 위치, 크기, 시차를 짝의 것으로 쓴다(앱의 `rawPhoto`). */
  bundle?: { id: string; partnerPath: string; role: "raw" | "picture" };
};

export type MetadataSummary = {
  /** 테이크아웃 모양의 JSON 수. */
  takeoutFiles: number;
  /** 같은 `title`의 JSON이 여럿이라 쓰지 않은 파일. */
  takeoutUnclear: string[];
  /** 이름만 같아 라이브로 묶지 않은 영상. 올림 목록에 따로 있다. */
  liveNameOnly: string[];
  liveUnclear: string[];
  rawNameOnly: string[];
  rawUnclear: string[];
  /** 날짜와 기종은 맞지만 JPEG가 잘렸거나 편집 프로그램을 거쳐 묶지 않은 RAW. */
  rawEdited: string[];
  /** 같은 이름의 짝 후보 가운데 못 읽은 파일이 있어 함께 미룬 파일(사본 포함). */
  pairBlocked: string[];
  /** 확장자가 형식과 맞지 않아 이름을 바꿔 올리는 파일. */
  renamed: string[];
  /** 애플 기기가 아닌 영상의 CreateDate를 UTC로 읽은 것. 카메라가 현지 시각을 적었으면 시차만큼 틀린다. */
  cameraVideos: string[];
};

export type MetadataOptions = {
  path: PathApi;
  source: Source;
  exif: ExifReader;
  probe: Probe;
  /** 이 PC의 시간대. 시험은 고정해서 넘긴다. */
  pcZone?: string;
  now?: () => number;
  /** 동시에 읽는 파일 수. exiftool 프로세스 수보다 조금 많게 둬서 프로세스가 놀지 않게 한다. */
  concurrency?: number;
  onProgress?: (done: number, total: number) => void;
};

/** exif_json의 한도. 사진 2만 장이 D1 무료 한도(500MB) 안쪽이 되는 크기다(설계 5.7). */
export const MAX_EXIF_JSON_BYTES = 8 * 1024;

/** exif_json에 넣지 않는 칸. 이 PC의 경로, 파일 시스템 값, exiftool 자신과 exiftool-vendored가 덧붙인 값이다. */
const NOT_EXIF = new Set([
  "SourceFile", "Directory", "FileName", "FileSize", "FileModifyDate", "FileAccessDate", "FileCreateDate", "FileInodeChangeDate",
  "FilePermissions", "FileAttributes", "ExifToolVersion", "Error", "Warning", "errors", "warnings", "tz", "tzSource",
  "zone", "zoneSource",
]);

const utf8Length = (text: string) => Buffer.byteLength(text, "utf8");

/** exiftool이 읽은 값을 JSON 글자로. 바이너리 칸은 빼고, 날짜는 파일에 적힌 글자 그대로 둔다. 넘치면 긴 값부터 뺀다. */
export function exifJson(tags: Tags, limit = MAX_EXIF_JSON_BYTES): string | null {
  const entries: [string, string][] = [];
  for (const [name, value] of Object.entries(tags as Record<string, unknown>)) {
    if (NOT_EXIF.has(name) || value === undefined || value === null || value instanceof BinaryField) continue;
    if (typeof value === "string" && /^\(Binary data \d+ bytes/.test(value)) continue;
    const plain = value instanceof ExifDateTime || value instanceof ExifDate || value instanceof ExifTime ? (value.rawValue ?? value.toString()) : value;
    const text = JSON.stringify(plain);
    if (text !== undefined) entries.push([name, text]);
  }
  // 긴 값부터 빼다 보면 같은 길이에서 순서가 갈리니, 이름으로 한 번 더 정해 결과를 늘 같게 한다.
  const removal = [...entries].sort((a, b) => utf8Length(b[1]) - utf8Length(a[1]) || (a[0] < b[0] ? -1 : 1));
  const dropped = new Set<string>();
  const render = () => `{${entries.filter(([name]) => !dropped.has(name)).map(([name, text]) => `${JSON.stringify(name)}:${text}`).join(",")}}`;
  let json = render();
  for (const [name] of removal) {
    if (utf8Length(json) <= limit) break;
    dropped.add(name);
    json = render();
  }
  return dropped.size === entries.length ? null : json;
}

const text = (value: unknown): string | null => {
  if (value instanceof ExifDateTime || value instanceof ExifDate || value instanceof ExifTime) return value.rawValue ?? null;
  return typeof value === "string" && value.trim() !== "" ? value.trim() : null;
};
const positive = (value: unknown) => (typeof value === "number" && Number.isInteger(value) && value > 0 ? value : null);

/** 사진의 돌린 뒤 크기. 못 찾으면 `null`. */
export function photoSize(t: Readonly<Record<string, unknown>>, format: PlannedFile["format"]): { width: number; height: number } | null {
  let width = positive(t.ImageWidth);
  let height = positive(t.ImageHeight);
  // RAW는 ImageWidth가 미리보기나 센서 칸의 값일 때가 있어, exiftool이 고른 크기(Composite:ImageSize)를 먼저 본다.
  const composite = typeof t.ImageSize === "string" ? /^(\d+)[x ](\d+)$/.exec(t.ImageSize) : null;
  if (composite !== null && (format.format === "raw" || width === null || height === null)) {
    width = Number(composite[1]);
    height = Number(composite[2]);
  }
  if (width === null || height === null || width <= 0 || height <= 0) return null;
  let sideways: boolean;
  if (format.format === "heif" || format.format === "avif") {
    // HEIF는 파일 안의 회전(irot)을 libheif가 풀 때 적용한다. EXIF 방향은 한 번 더 적용하지 않는다(설계 2.3).
    const rotation = String(t.Rotation ?? "");
    sideways = /\b(90|270)\b/.test(rotation);
  } else {
    sideways = typeof t.Orientation === "number" && t.Orientation >= 5 && t.Orientation <= 8;
  }
  return sideways ? { width: height, height: width } : { width, height };
}

function location(t: Readonly<Record<string, unknown>>): { lat: number; lng: number } | null {
  const lat = t.GPSLatitude;
  const lng = t.GPSLongitude;
  if (typeof lat !== "number" || typeof lng !== "number" || !Number.isFinite(lat) || !Number.isFinite(lng)) return null;
  if (Math.abs(lat) > 90 || Math.abs(lng) > 180 || (lat === 0 && lng === 0)) return null;
  return { lat, lng };
}

const SCREENSHOT_NAME = /^(screenshot|screen shot|스크린샷)/i;
const SCREEN_RECORDING_NAME = /^(screenrecording|screen recording|rpreplay)/i;

/**
 * 서버는 파일 이름의 확장자(영숫자 1~8자)로 저장 키를 정하고 아니면 거절한다. 웹 올리기와 같은 규칙으로, 내용의 형식과
 * 맞는 확장자가 아니면(`IMG_1.jpg_original`, `photo.사진`, 확장자 없음) 형식의 확장자로 바꾼다.
 */
function uploadName(segments: readonly string[], format: PlannedFile["format"]): string {
  return webUploadName(segments.at(-1)!.normalize("NFC"), format.extension);
}

/** 묶음 번호. 두 파일의 내용으로 정해서 계획을 다시 만들어도, 이어 올려도 같은 번호다. */
export function bundleIdOf(pictureSha: string, rawSha: string): string {
  return `pc-${createHash("sha256").update(`${pictureSha}:${rawSha}`).digest("hex").slice(0, 32)}`;
}

async function mapLimit<T, R>(items: readonly T[], limit: number, work: (item: T) => Promise<R>, onEach?: () => void): Promise<R[]> {
  const results = new Array<R>(items.length);
  let next = 0;
  const lane = async () => {
    while (next < items.length) {
      const index = next++;
      results[index] = await work(items[index]!);
      onEach?.();
    }
  };
  await Promise.all(Array.from({ length: Math.max(1, Math.min(limit, items.length)) }, lane));
  return results;
}

/**
 * 짝을 따라 옮기거나 못 올리게 된 파일이 있으니 만들 폴더를 다시 센다. RAW는 짝 JPEG가 가는 폴더로만 옮겨서
 * 새 폴더가 생기지 않는다. 올릴 파일이 하나도 남지 않은 폴더는 만들지 않는다.
 */
function foldersAfter(folders: readonly AppFolder[], outcomes: readonly Outcome[]): AppFolder[] {
  const direct = new Map<string, number>();
  const used = new Set<string>();
  for (const o of outcomes) {
    if (o.status !== "upload") continue;
    direct.set(JSON.stringify(o.folder), (direct.get(JSON.stringify(o.folder)) ?? 0) + 1);
    for (let depth = 1; depth <= o.folder.length; depth++) used.add(JSON.stringify(o.folder.slice(0, depth)));
  }
  return folders.filter((f) => used.has(JSON.stringify(f.names))).map((f) => ({ ...f, files: direct.get(JSON.stringify(f.names)) ?? 0 }));
}

/** 기록에 쓰는 칸. 2만 장의 태그 전체를 끝까지 들고 있지 않게, 읽자마자 이 칸과 exif_json 글자만 남긴다. */
const PICKED = [
  "ImageWidth", "ImageHeight", "ImageSize", "Orientation", "Rotation", "GPSLatitude", "GPSLongitude",
  "DateTimeOriginal", "CreationDate", "CreateDate", "tz", "tzSource", "ContentIdentifier", "Make", "Model", "UserComment",
  "Software",
] as const;
type Picked = { [K in (typeof PICKED)[number]]?: unknown } & { exifJson: string | null };

/** 날짜는 파일에 적힌 글자로 바꿔 둔다. exiftool-vendored가 시간대를 붙여 바꾼 값이 아니라 원래 값을 본다. */
export function pick(tags: Tags): Picked {
  const t = tags as unknown as Record<string, unknown>;
  const picked: Picked = { exifJson: exifJson(tags) };
  for (const name of PICKED) {
    const value = t[name];
    picked[name] = value instanceof ExifDateTime || value instanceof ExifDate || value instanceof ExifTime ? (value.rawValue ?? undefined) : value;
  }
  return picked;
}

const PAIR_BLOCKED = "짝 파일을 못 읽어 함께 미뤘어요";

type Read = { ok: true; tags: Picked } | { ok: false; reason: string };

export async function describePlan(plan: Plan, options: MetadataOptions): Promise<Plan> {
  const { path: p } = options;
  const pcZone = options.pcZone ?? Intl.DateTimeFormat().resolvedOptions().timeZone;
  const nowMs = (options.now ?? Date.now)();
  const copies = plan.outcomes.filter((o): o is Extract<Outcome, { status: "upload" | "duplicate" }> => o.status === "upload" || o.status === "duplicate");
  const homes = plan.outcomes.filter((o): o is Extract<Outcome, { status: "upload" }> => o.status === "upload");

  // 1. 내용마다 한 번 읽는다. 한 파일이 멈추거나 깨져도 그 파일만 못 읽음이다.
  let done = 0;
  const reads = new Map<string, Read>();
  await mapLimit(
    homes,
    options.concurrency ?? 8,
    async (home) => {
      try {
        reads.set(home.sha256, { ok: true, tags: pick(await options.exif.read(home.path)) });
      } catch (error) {
        reads.set(home.sha256, { ok: false, reason: `사진 정보를 읽지 못했어요: ${error instanceof Error ? error.message : error}` });
      }
    },
    () => options.onProgress?.(++done, homes.length),
  );
  const tagsOf = (sha: string) => {
    const read = reads.get(sha);
    return read?.ok === true ? read.tags : null;
  };

  // 짝 후보(같은 폴더, 같은 이름의 사진과 영상이나 RAW)에 못 읽은 파일이 있으면 묶음 전체를 미룬다.
  // 읽은 것만 올리면 짝이 없는 한 장으로 서버에 기록되고, 그 뒤에는 짝을 다시 붙일 수 없다.
  // 같은 내용이 다른 폴더의 짝 후보에도 있으면 그쪽도 함께 미룬다. 내용(SHA-256)마다 한 번만 올라가기 때문이다.
  // 짝이 될 수 있는 형식만 본다. 같은 이름의 PNG를 못 읽었다고 멀쩡한 라이브 짝을 미루지 않는다.
  const stemGroups = new Map<string, (typeof copies)[number][]>();
  for (const copy of copies) {
    if (!isPairAnchor(copy.format) && !isPairPartner(copy.format)) continue;
    const key = stemKey(copy.segments);
    stemGroups.set(key, [...(stemGroups.get(key) ?? []), copy]);
  }
  const pairGroups = [...stemGroups.values()].filter((group) => group.some((c) => isPairAnchor(c.format)) && group.some((c) => isPairPartner(c.format)));
  const blocked = new Set<string>();
  for (const group of pairGroups) if (group.some((c) => reads.get(c.sha256)?.ok === false)) for (const c of group) blocked.add(c.sha256);
  for (let grew = blocked.size > 0; grew; ) {
    grew = false;
    for (const group of pairGroups) {
      if (!group.some((c) => blocked.has(c.sha256))) continue;
      for (const c of group) if (!blocked.has(c.sha256)) (blocked.add(c.sha256), (grew = true));
    }
  }
  const usable = (sha: string) => !blocked.has(sha) && reads.get(sha)?.ok === true;

  // 2. 테이크아웃 JSON. 계획에서 "정보 파일(.json)"로 건너뛴 것만 읽는다.
  const jsonFiles = plan.outcomes.filter((o) => o.status === "skipped" && o.item === "file" && /\.json$/i.test(o.path)).map((o) => o.path);
  const takeout = await indexTakeout(p, options.source, jsonFiles, homes.map((o) => o.path));

  // 3. 짝. 같은 사진의 다른 사본도 넣어야 "HEIC는 첫 폴더, 짝 MOV는 둘째 폴더"에서 짝을 놓치지 않는다.
  const candidates: PairCandidate[] = [];
  for (const copy of copies) {
    const tags = tagsOf(copy.sha256);
    if (tags === null || !usable(copy.sha256)) continue;
    const size = photoSize(tags, copy.format);
    candidates.push({
      path: copy.path,
      segments: copy.segments,
      sha256: copy.sha256,
      format: copy.format,
      contentId: text(tags.ContentIdentifier),
      originalDate: text(tags.DateTimeOriginal),
      make: text(tags.Make),
      model: text(tags.Model),
      aspect: size === null ? null : Math.max(size.width, size.height) / Math.min(size.width, size.height),
      software: text(tags.Software),
    });
  }
  const pairs = findPairs(candidates);
  const rawOf = pairs.raw;
  const pictureOfRaw = new Map([...rawOf].map(([picture, raw]) => [raw, picture]));
  const homeOf = new Map(homes.map((home) => [home.sha256, home]));
  const photoOfVideo = new Map([...pairs.live].map(([photo, video]) => [video, photo]));

  // 4. 영상은 ffprobe로 크기와 길이. 라이브에 붙는 영상은 따로 기록하지 않아서 읽지 않는다.
  const probes = new Map<string, VideoInfo | string>();
  const videoHomes = homes.filter((home) => home.format.kind === "video" && !photoOfVideo.has(home.sha256) && usable(home.sha256));
  await mapLimit(videoHomes, 2, async (home) => {
    try {
      probes.set(home.sha256, await options.probe(home.path));
    } catch (error) {
      probes.set(home.sha256, error instanceof Error ? error.message : String(error));
    }
  });

  /** 사진이나 영상 한 장의 기록. RAW 짝의 RAW는 아래에서 짝의 것을 옮긴다. */
  const describe = (home: PlannedFile, t: Picked): Meta | string => {
    const isVideo = home.format.kind === "video";
    let size: { width: number; height: number } | null;
    let durationMs: number | null = null;
    if (isVideo) {
      const probe = probes.get(home.sha256);
      if (probe === undefined || typeof probe === "string") return probe ?? "영상 정보를 읽지 못했어요";
      size = probe;
      durationMs = probe.durationMs;
    } else {
      size = photoSize(t, home.format);
    }
    if (size === null) return "사진의 크기를 읽지 못했어요";
    const tzSource = text(t.tzSource);
    const zone = text(t.tz);
    const fromTakeout = takeout.matched.get(home.path) ?? null;
    const taken = chooseTakenAt({
      isVideo,
      exifOriginal: text(t.DateTimeOriginal),
      quicktimeLocal: text(t.CreationDate),
      quicktimeUtc: text(t.CreateDate),
      appleDevice: /apple/i.test(text(t.Make) ?? ""),
      takeoutSeconds: fromTakeout?.takenSeconds ?? null,
      fileName: home.segments.at(-1)!,
      mtimeMs: home.mtimeMs,
      // 영상에 시간대가 없을 때 exiftool-vendored가 UTC로 두는 것(defaultVideosToUTC)은 파일이 알려 준 시간대가 아니다.
      fileZone: zone !== null && tzSource !== null && tzSource !== "defaultVideosToUTC" ? { zone, source: /GPS/i.test(tzSource) ? "gps" : "file" } : null,
      pcZone,
      nowMs,
    });
    const fileLocation = location(t);
    const place = fileLocation ?? fromTakeout?.location ?? null;
    const name = home.segments.at(-1)!.normalize("NFC");
    const video = pairs.live.get(home.sha256);
    const videoHome = video === undefined ? undefined : homeOf.get(video);
    let kind: PhotoFields["kind"];
    if (videoHome !== undefined) kind = "live";
    else if (isVideo) kind = SCREEN_RECORDING_NAME.test(name) ? "screen_recording" : "video";
    else if (home.format.format !== "raw" && (text(t.UserComment) === "Screenshot" || SCREENSHOT_NAME.test(name))) kind = "screenshot";
    else kind = "photo";
    return {
      fields: {
        file_name: uploadName(home.segments, home.format),
        mime: home.format.mime,
        bytes: home.size,
        sha256: home.sha256,
        md5: home.md5,
        width: size.width,
        height: size.height,
        duration_ms: isVideo ? durationMs : null,
        kind,
        taken_at_original: taken.takenAtOriginal,
        tz_offset: taken.tzOffset,
        lat: place?.lat ?? null,
        lng: place?.lng ?? null,
        exif_json: t.exifJson,
        source: "photo_library",
        source_asset_id: null,
        ...(videoHome === undefined ? {} : { live_video: { sha256: videoHome.sha256, bytes: videoHome.size, md5: videoHome.md5 } }),
      },
      takenAtSource: taken.takenAtSource,
      tzSource: taken.tzSource,
      locationSource: fileLocation !== null ? "file" : place !== null ? "takeout" : null,
      ...(videoHome === undefined ? {} : { livePath: videoHome.path }),
    };
  };

  // 5. 결과. 같은 내용의 사본은 S1이 고른 자리를 따르고, 짝의 상대는 짝을 따라간다.
  const metas = new Map<string, Meta | string>();
  for (const home of homes) {
    const tags = tagsOf(home.sha256);
    if (tags === null || !usable(home.sha256)) continue;
    if (photoOfVideo.has(home.sha256) || pictureOfRaw.has(home.sha256)) continue;
    metas.set(home.sha256, describe(home, tags));
  }
  for (const [pictureSha, rawSha] of rawOf) {
    const picture = metas.get(pictureSha);
    const raw = homeOf.get(rawSha);
    const pictureHome = homeOf.get(pictureSha);
    if (raw === undefined || pictureHome === undefined) continue;
    if (picture === undefined || typeof picture === "string") {
      // 짝 JPEG를 못 읽으면 RAW도 미룬다(설계 2.3). RAW만 올리면 날짜와 크기를 짝에서 받지 못한다.
      metas.set(rawSha, `짝 사진(${pictureHome.path})을 읽지 못해 함께 미뤘어요`);
      continue;
    }
    const id = bundleIdOf(pictureSha, rawSha);
    picture.fields.bundle_id = id;
    picture.fields.source_asset_id = `pc:${id}`;
    picture.bundle = { id, partnerPath: raw.path, role: "picture" };
    const { width, height, taken_at_original, tz_offset, lat, lng, source, source_asset_id } = picture.fields;
    metas.set(rawSha, {
      fields: {
        file_name: uploadName(raw.segments, raw.format),
        mime: raw.format.mime,
        bytes: raw.size,
        sha256: raw.sha256,
        md5: raw.md5,
        width,
        height,
        duration_ms: null,
        kind: "photo",
        taken_at_original,
        tz_offset,
        lat,
        lng,
        exif_json: tagsOf(rawSha)!.exifJson,
        source,
        source_asset_id,
        bundle_id: id,
      },
      takenAtSource: picture.takenAtSource,
      tzSource: picture.tzSource,
      locationSource: picture.locationSource,
      bundle: { id, partnerPath: pictureHome.path, role: "raw" },
    });
  }

  /** 그 내용을 못 올리는 이유. 라이브 영상은 짝 사진을 따른다. 짝 사진만 올라가고 영상이 조용히 빠지지 않게 함께 미룬다. */
  const failureOf = (sha: string): string | null => {
    const read = reads.get(sha)!;
    if (!read.ok) return read.reason;
    if (blocked.has(sha)) return PAIR_BLOCKED;
    const photo = photoOfVideo.get(sha);
    if (photo !== undefined) return typeof metas.get(photo) === "string" ? `짝 사진(${homeOf.get(photo)!.path})을 못 올려 함께 미뤘어요` : null;
    const meta = metas.get(sha);
    return typeof meta === "string" ? meta : null;
  };

  const rejectedOf = (o: Extract<Outcome, { status: "upload" | "duplicate" }>, reason: string): Outcome => ({
    status: "rejected",
    path: o.path,
    segments: o.segments,
    item: "file",
    reason,
  });
  const outcomes = plan.outcomes.map((o): Outcome => {
    if (o.status !== "upload" && o.status !== "duplicate") return o;
    const failure = failureOf(o.sha256);
    if (o.status === "duplicate") return failure === null ? o : rejectedOf(o, `같은 사진(${o.keptPath})을 못 올려요. ${failure}`);
    if (failure !== null) return rejectedOf(o, failure);
    const photo = photoOfVideo.get(o.sha256);
    if (photo !== undefined) return { ...o, status: "live_video", photoPath: homeOf.get(photo)!.path };
    const meta = metas.get(o.sha256) as Meta;
    // RAW는 짝 JPEG가 가는 폴더로 간다. 같은 사진이 여러 폴더에 있어 JPEG가 다른 폴더로 가도 한 칸이 갈라지지 않는다.
    const folder: AppPath = meta.bundle?.role === "raw" ? homeOf.get(pictureOfRaw.get(o.sha256)!)!.folder : o.folder;
    return { ...o, folder, meta };
  });

  const standalone = new Set(outcomes.filter((o) => o.status === "upload").map((o) => o.path));
  return {
    ...plan,
    outcomes,
    folders: foldersAfter(plan.folders, outcomes),
    metadata: {
      takeoutFiles: takeout.takeoutFiles,
      takeoutUnclear: takeout.ambiguous,
      // 다른 폴더의 사본이 짝으로 묶였거나 같은 사진으로 건너뛴 것은 따로 올리지 않으니 세지 않는다.
      liveNameOnly: pairs.liveNameOnly.filter((path) => standalone.has(path)),
      liveUnclear: pairs.liveUnclear.filter((path) => standalone.has(path)),
      rawNameOnly: pairs.rawNameOnly.filter((path) => standalone.has(path)),
      rawUnclear: pairs.rawUnclear.filter((path) => standalone.has(path)),
      rawEdited: pairs.rawEdited.filter((path) => standalone.has(path)),
      pairBlocked: outcomes.filter((o) => o.status === "rejected" && o.reason.endsWith(PAIR_BLOCKED)).map((o) => o.path),
      renamed: outcomes.flatMap((o) => (o.status === "upload" && o.meta !== undefined && o.meta.fields.file_name !== o.segments.at(-1)!.normalize("NFC") ? [o.path] : [])),
      cameraVideos: outcomes.flatMap((o) => (o.status === "upload" && o.meta?.takenAtSource === "quicktime_camera" ? [o.path] : [])),
    },
  };
}
