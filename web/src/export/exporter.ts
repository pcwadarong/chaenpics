/**
 * 고른 사진, 폴더, 전체를 ZIP으로 만든다. 원본은 한 장씩 받아 바로 ZIP에 흘려 쓴다.
 *
 * 순서:
 * 1. 목록을 같은 시점으로 다시 받는다. 그사이 휴지통으로 간 사진은 빼고 알린다(docs/PLAN.md "내보내기 직전에 사진을 다시 읽어요").
 * 2. 사진마다 원본을 받으며 SHA-256과 크기를 잰다. 다시 받은 목록의 그 사진 값과 다르면 ZIP에서 머리말부터 잘라 낸다.
 *    라이브 포토면 영상을 먼저 메모리에 받아 영상 키의 SHA-256과 견주고, 사진을 넣은 뒤 같은 이름의 `.mov`로 넣는다.
 * 3. 전체 빼내기면 사진 옆에 정보 JSON을, 맨 끝에 `chaenpics.json`을 넣는다.
 * 4. 담은 장 수 + 뺀 장 수가 대상 장 수와 같은지, 담은 영상 + 뺀 영상이 라이브 포토 수와 같은지 본다.
 *
 * 원본은 그 사진 id로 받은 바이트를 그 사진의 SHA-256과 견줘서만 넣는다. 한 번에 한 장만 받으므로 다른 사진의 바이트가 섞일 자리가 없다.
 */
import { createSHA256, type IHasher } from "hash-wasm";
import type { Photo } from "../api/types.ts";
import { FileLoadError } from "../files/fileLoader.ts";
import { buildLibrary, folderIdsUnder, folderPath, type Library, type LibraryLists, takenAt } from "../library/library.ts";
import {
  type Excluded,
  type ExcludedReason,
  type ExcludedVideoReason,
  INFO_SUFFIX,
  type Included,
  type IncludedVideo,
  jsonBytes,
  type LiveVideos,
  MANIFEST_NAME,
  manifest,
  photoInfo,
} from "./info.ts";
import { ExportNames, fileExtension, shotFileName, withExtension } from "./names.ts";
import { type OriginalOptions, originalChunks, RateLimitedError, SessionError } from "./originals.ts";
import { type Sink, ZipWriter } from "./zip.ts";

/** 시트를 열 때 화면이 본 사진. 다시 읽은 목록과 견줘 그사이 빠진 사진을 이름과 함께 알린다. */
export type SeenPhoto = Pick<Photo, "id" | "file_name">;

/**
 * 무엇을 내보내나. `seen`과 `photos`는 시트를 열 때 화면이 본 사진이다.
 * - `all`: 전체 빼내기. 원본과 정보 JSON, 목록.
 * - `folder`: 그 폴더와 하위 폴더의 사진. 원본만.
 * - `photos`: 화면에 보이던 사진(거른 폴더, 검색 결과). 원본만.
 */
export type Scope =
  | { kind: "all"; seen: readonly SeenPhoto[] }
  | { kind: "folder"; folderId: string; seen: readonly SeenPhoto[] }
  | { kind: "photos"; photos: readonly SeenPhoto[] };

/** ZIP을 적을 곳. 크롬은 한 파일, 사파리는 `partLimit` 바이트씩 묶음으로 나눈다(`sinks.ts`). */
export type Destination = {
  partLimit: number | null;
  /** `part`는 1부터. 다 쓴 묶음은 `close`로 넘긴다. 사용자가 받을 때까지 기다려도 된다. */
  open(part: number): Promise<{ sink: Sink; close(): Promise<void> }>;
  /** 취소나 오류. 만들던 파일을 버린다. */
  abort(): Promise<void>;
};

/**
 * `done`/`total`은 사진 장 수, `videos`/`videoTotal`은 라이브 영상 수다. 영상은 사진과 따로 센다.
 * `bytes`/`totalBytes`는 사진 원본만 센다. 서버가 영상의 크기를 적어 두지 않아 받기 전에는 모른다.
 */
export type Progress = { done: number; total: number; videos: number; videoTotal: number; bytes: number; totalBytes: number; part: number };

export type ExportResult = {
  /** 시트를 열 때 본 장 수와 그 뒤 새로 들어온 장 수의 합. 담은 것과 뺀 것의 합과 같다. */
  total: number;
  /** 시트를 연 뒤 폴더나 전체에 새로 들어와 함께 담으려 한 장 수. */
  added: number;
  included: Included[];
  excluded: Excluded[];
  /** 라이브 영상. `total`은 대상 사진 중 라이브 포토 수이고 담은 것과 뺀 것의 합과 같다. */
  live: LiveVideos;
  parts: number;
};

export type ExportOptions = {
  scope: Scope;
  readLists: () => Promise<LibraryLists>;
  destination: Destination;
  original?: OriginalOptions;
  signal?: AbortSignal;
  onProgress?: (progress: Progress) => void;
  /** 네트워크 오류나 5xx로 받지 못한 원본을 다시 받기 전에 기다리는 시간. 길이가 다시 받는 횟수다. */
  retryDelays?: readonly number[];
  /** 429로 받지 못한 원본을 다시 받기 전에 기다리는 시간. `Retry-After`가 더 길면 그만큼(최대 5분) 기다린다. 길이가 다시 받는 횟수다. */
  rateLimitDelays?: readonly number[];
  now?: () => Date;
};

export class FolderGoneError extends Error {
  constructor() {
    super("내보낼 폴더가 없어졌어요");
    this.name = "FolderGoneError";
  }
}

/**
 * 다시 읽은 목록에서 대상 사진과, 시트를 열 때 봤는데 빠진 사진.
 * 빠진 사진은 휴지통으로 갔거나 지워졌으면 `gone`, 폴더 밖으로 옮겨졌으면 `moved`다(docs/PLAN.md "그 사이에 휴지통으로 간 사진은 빼고 알려요").
 * 시트를 연 뒤 폴더나 전체에 새로 들어온 사진은 담고 `added`로 센다.
 * 순서는 폴더 나무 순서(맨 위부터, 앱의 폴더 순서), 폴더 안에서는 먼저 찍은 것부터다.
 */
export function planExport(library: Library, scope: Scope): { photos: Photo[]; gone: Excluded[]; seen: number; added: number } {
  const ordered = treeOrder(library);
  const seen = scope.kind === "photos" ? scope.photos : scope.seen;
  const photos = (() => {
    if (scope.kind === "all") return ordered;
    if (scope.kind === "photos") {
      const wanted = new Set(seen.map((photo) => photo.id));
      return ordered.filter((photo) => wanted.has(photo.id));
    }
    if (!library.folderById.has(scope.folderId)) throw new FolderGoneError();
    const ids = folderIdsUnder(library, scope.folderId);
    return ordered.filter((photo) => ids.has(photo.folder_id));
  })();
  const inScope = new Set(photos.map((photo) => photo.id));
  const seenIds = new Set(seen.map((photo) => photo.id));
  const gone = seen
    .filter((photo) => !inScope.has(photo.id))
    .map(
      (photo): Excluded => ({
        photoId: photo.id,
        fileName: photo.file_name,
        reason: library.photoById.has(photo.id) ? "moved" : "gone",
      }),
    );
  return { photos, gone, seen: seen.length, added: photos.filter((photo) => !seenIds.has(photo.id)).length };
}

function treeOrder(library: Library): Photo[] {
  const rank = new Map<string, number>();
  const visit = (parentId: string | null) => {
    for (const folder of library.childrenOf.get(parentId) ?? []) {
      rank.set(folder.id, rank.size);
      visit(folder.id);
    }
  };
  visit(null);
  // 모르는 폴더에 든 사진은 맨 뒤, ZIP의 맨 위에 둔다.
  const folderRank = (photo: Photo) => rank.get(photo.folder_id) ?? rank.size;
  const compare = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);
  return library.photos.toSorted((a, b) => folderRank(a) - folderRank(b) || compare(takenAt(a), takenAt(b)) || compare(a.id, b.id));
}

export async function exportZip({
  scope,
  readLists,
  destination,
  original = {},
  signal,
  onProgress = () => {},
  retryDelays = [1_000, 3_000],
  rateLimitDelays = [2_000, 5_000, 15_000, 30_000, 60_000],
  now = () => new Date(),
}: ExportOptions): Promise<ExportResult> {
  const lists = await readLists();
  const library = buildLibrary(lists);
  const { photos, gone, seen, added } = planExport(library, scope);
  const withInfo = scope.kind === "all";
  // 고른 사진이 모두 휴지통으로 갔으면 빈 ZIP을 만들지 않는다.
  if (photos.length === 0 && !withInfo) {
    await destination.abort();
    return { total: gone.length, added, included: [], excluded: gone, live: { total: 0, included: [], excluded: [] }, parts: 0 };
  }
  const exportedAt = now();
  const names = new ExportNames();
  if (withInfo) names.reserve(MANIFEST_NAME);

  const included: Included[] = [];
  const excluded: Excluded[] = [...gone];
  const live: LiveVideos = { total: photos.filter(isLive).length, included: [], excluded: [] };
  const totalBytes = photos.reduce((sum, photo) => sum + photo.bytes, 0);
  let doneBytes = 0;
  let part = 1;
  let current = await openPart(part);
  /** 사진마다 새로 만들지 않고 하나를 다시 쓴다. */
  const sha256 = await createSHA256();

  async function openPart(number: number) {
    const opened = await destination.open(number);
    return { ...opened, zip: new ZipWriter(opened.sink, exportedAt) };
  }

  const report = () =>
    onProgress({
      done: included.length + excluded.length - gone.length,
      total: photos.length,
      videos: live.included.length + live.excluded.length,
      videoTotal: live.total,
      bytes: doneBytes,
      totalBytes,
      part,
    });
  const delays = { retryDelays, rateLimitDelays };

  try {
    report();
    for (const photo of photos) {
      signal?.throwIfAborted();
      // 라이브 영상은 몇 MB라 먼저 메모리에 받아 둔다. 크기를 알아야 묶음을 나눌 때 사진과 같은 묶음에 넣을 수 있다.
      const video = isLive(photo) ? await liveVideo(sha256, photo, { ...original, signal }, delays) : null;
      const videoBytes = video !== null && typeof video !== "string" ? video.bytes.length : 0;
      // 묶음이 넘치면 다음 묶음으로. 한 장이 한도보다 크면 그 장만 든 묶음이 된다.
      if (
        destination.partLimit !== null &&
        current.zip.count > 0 &&
        current.zip.offset + photo.bytes + videoBytes > destination.partLimit
      ) {
        await current.zip.finish();
        await current.close();
        part += 1;
        current = await openPart(part);
      }
      const directory = names.directory(folderPath(library, photo.folder_id));
      // 영상을 받지 못했어도 이름은 맡아 둔다. 영상이 있고 없고에 따라 다른 사진의 번호가 바뀌지 않게.
      const videoExtension = liveVideoExtension(photo);
      const path = names.file(shotFileName(photo), directory, withInfo ? [INFO_SUFFIX] : [], isLive(photo) ? [videoExtension] : []);
      const reason = await addOriginal(current.zip, sha256, photo, path, { ...original, signal }, delays);
      doneBytes += photo.bytes;
      if (reason !== null) {
        excluded.push({ photoId: photo.id, fileName: photo.file_name, reason });
        if (isLive(photo)) live.excluded.push({ photoId: photo.id, fileName: photo.file_name, reason: "photo_excluded" });
        report();
        continue;
      }
      let includedVideo: IncludedVideo | null = null;
      if (typeof video === "string") {
        live.excluded.push({ photoId: photo.id, fileName: photo.file_name, reason: video });
      } else if (video !== null) {
        includedVideo = {
          photoId: photo.id,
          path: withExtension(path, videoExtension),
          sha256: video.sha256,
          bytes: video.bytes.length,
          part,
        };
        await current.zip.add(includedVideo.path, video.bytes);
        live.included.push(includedVideo);
      }
      if (withInfo) await current.zip.add(path + INFO_SUFFIX, jsonBytes(photoInfo(library, photo, includedVideo)));
      included.push({ photo, path, part });
      report();
    }
    signal?.throwIfAborted();
    if (included.length + excluded.length !== photos.length + gone.length) {
      throw new Error(`담은 ${included.length}장과 뺀 ${excluded.length}장의 합이 대상 ${photos.length + gone.length}장과 달라요`);
    }
    if (live.included.length + live.excluded.length !== live.total) {
      throw new Error(
        `담은 영상 ${live.included.length}개와 뺀 영상 ${live.excluded.length}개의 합이 라이브 포토 ${live.total}장과 달라요`,
      );
    }
    if (withInfo) {
      const days = lists.memos.filter((memo) => memo.target_kind === "day");
      const list = manifest({
        library,
        lists,
        days,
        exportedAt,
        seen,
        added,
        server: photos.length,
        included,
        excluded,
        live,
        parts: part,
      });
      await current.zip.add(MANIFEST_NAME, jsonBytes(list));
    }
    // 마지막 묶음의 사진이 모두 빠졌으면 빈 ZIP을 넘기지 않는다.
    if (current.zip.count === 0) {
      await destination.abort();
      part -= 1;
    } else {
      await current.zip.finish();
      await current.close();
    }
  } catch (error) {
    await destination.abort().catch(() => {});
    throw error;
  }
  return { total: photos.length + gone.length, added, included, excluded, live, parts: part };
}

const isLive = (photo: Photo) => photo.live_video_key != null;

/** 영상 키 `live/{sha256}.mov`의 해시(api/src/storage.ts `liveVideoKey`). 모양이 다르면 견줄 값이 없어 `null`. */
function liveVideoSha(photo: Photo): string | null {
  return /^live\/([0-9a-f]{64})\.mov$/i.exec(photo.live_video_key ?? "")?.[1]?.toLowerCase() ?? null;
}

/** 사진과 같은 이름에 붙일 영상의 확장자. 원본도 `.mov`인 드문 경우에는 사진 파일과 같아지지 않게 `.live.mov`로 둔다. */
function liveVideoExtension(photo: Photo): string {
  return fileExtension(photo) === "mov" ? ".live.mov" : ".mov";
}

/**
 * 원본 한 장을 ZIP에 쓴다. 넣지 못했으면 그 이유를 주고, ZIP은 이 장을 쓰기 전과 같다.
 * 네트워크 오류나 5xx는 잘라 낸 뒤 `retryDelays`만큼 다시 받는다. 2만 장을 받는 중 한 번 끊겼다고 그 장이 빠지면 전체를 다시 돌려야 한다.
 * 429는 서버가 잠깐 쉬라는 뜻이라 `rateLimitDelays`로 따로 센다. 네트워크 오류와 한 횟수로 세면 몇 번 쉬라는 말에 사진이 빠진다.
 * 해시나 크기가 다른 것, 서버가 없다고 한 것은 다시 받아도 같아서 다시 받지 않는다.
 * 취소와 로그인 실패(`SessionError`)는 이유가 아니라 그대로 던진다. 로그인 실패는 다음 장도 같아서 사진마다 빼면 빈 ZIP이 성공으로 끝난다.
 */
function addOriginal(
  zip: ZipWriter,
  sha256: IHasher,
  photo: Photo,
  path: string,
  options: OriginalOptions,
  delays: Delays,
): Promise<ExcludedReason | null> {
  return retrying(() => tryOriginal(zip, sha256, photo, path, options), "failed", delays, options.signal);
}

type LiveVideo = { bytes: Uint8Array; sha256: string };

/**
 * 라이브 영상 하나를 메모리에 받는다. 다시 받기와 이유는 원본(`addOriginal`)과 같고, 넣지 못하면 그 이유를 준다.
 * 영상의 SHA-256은 영상 키에 있다. 크기는 서버가 적어 두지 않아 SHA-256만 견준다.
 */
function liveVideo(sha256: IHasher, photo: Photo, options: OriginalOptions, delays: Delays): Promise<LiveVideo | ExcludedVideoReason> {
  const expected = liveVideoSha(photo);
  // 키의 모양이 다르면 받아도 견줄 값이 없어 넣지 않는다. 확인하지 못한 바이트를 원본처럼 남기지 않는다.
  if (expected === null) return Promise.resolve("failed");
  return retrying(() => tryLiveVideo(sha256, photo.id, expected, options), "failed", delays, options.signal);
}

type Delays = { retryDelays: readonly number[]; rateLimitDelays: readonly number[] };
/** 한 번 받아 본 결과. 끝났으면 `done`, 네트워크 오류나 5xx면 `retry`, 429면 `retryAfter`. */
type Attempt<T> = { done: T } | "retry" | { retryAfter: number | null };

async function retrying<T>(attempt: () => Promise<Attempt<T>>, failed: T, delays: Delays, signal: AbortSignal | undefined): Promise<T> {
  let retries = 0;
  let rateLimited = 0;
  for (;;) {
    const outcome = await attempt();
    if (outcome === "retry") {
      const delay = delays.retryDelays[retries++];
      if (delay === undefined) return failed;
      await wait(delay, signal);
      continue;
    }
    if ("done" in outcome) return outcome.done;
    const delay = delays.rateLimitDelays[rateLimited++];
    if (delay === undefined) return failed;
    await wait(Math.max(delay, Math.min(outcome.retryAfter ?? 0, MAX_RETRY_AFTER)), signal);
  }
}

/** 받다 난 오류를 다시 받을지, 어떤 이유로 뺄지로 나눈다. 취소와 로그인 실패는 그대로 던진다. */
function downloadProblem(
  error: unknown,
  signal: AbortSignal | undefined,
): "retry" | { retryAfter: number | null } | "photo_not_found" | "file_missing" | "failed" {
  if (signal?.aborted || error instanceof SessionError) throw error;
  if (error instanceof RateLimitedError) return { retryAfter: error.retryAfter };
  if (!(error instanceof FileLoadError)) return "retry";
  if (error.problem === "photo_not_found" || error.problem === "file_missing") return error.problem;
  return error.problem === "failed" && error.status >= 500 ? "retry" : "failed";
}

/** `Retry-After`를 따르는 가장 긴 시간. 서버가 한 시간을 말해도 시트를 한 시간 멈춰 두지 않고, 그 뒤에도 429면 그 장을 뺀다. */
const MAX_RETRY_AFTER = 5 * 60_000;

/** 기다리는 중에 취소되면 바로 끝난다. 3초를 다 채운 뒤에야 멈추면 그만두기가 안 듣는 것처럼 보인다. */
function wait(ms: number, signal: AbortSignal | undefined): Promise<void> {
  return new Promise((resolve, reject) => {
    signal?.throwIfAborted();
    const stop = () => {
      clearTimeout(timer);
      reject(signal?.reason);
    };
    const timer = setTimeout(() => {
      signal?.removeEventListener("abort", stop);
      resolve();
    }, ms);
    signal?.addEventListener("abort", stop, { once: true });
  });
}

/** 받는 쪽에서 난 오류. ZIP에 쓰다 난 오류(디스크 가득 참 등)는 다시 받아도 낫지 않으니 이것과 가른다. */
class DownloadError extends Error {
  constructor(readonly original: unknown) {
    super("download failed", { cause: original });
  }
}

async function* downloaded(source: AsyncIterable<Uint8Array>): AsyncGenerator<Uint8Array> {
  try {
    yield* source;
  } catch (error) {
    throw new DownloadError(error);
  }
}

async function tryOriginal(
  zip: ZipWriter,
  sha256: IHasher,
  photo: Photo,
  path: string,
  options: OriginalOptions,
): Promise<Attempt<ExcludedReason | null>> {
  sha256.init();
  let written = 0;
  await zip.begin(path, photo.bytes);
  try {
    for await (const chunk of downloaded(originalChunks(photo.id, options))) {
      // 기록보다 크면 더 받지 않는다. 머리말에 적은 크기를 넘겨 쓰지 않게.
      if (written + chunk.length > photo.bytes) {
        await zip.drop();
        return { done: "damaged" };
      }
      sha256.update(chunk);
      written += chunk.length;
      await zip.append(chunk);
    }
  } catch (thrown) {
    if (!(thrown instanceof DownloadError)) throw thrown;
    await zip.drop();
    const problem = downloadProblem(thrown.original, options.signal);
    return typeof problem === "string" && problem !== "retry" ? { done: problem } : problem;
  }
  if (written !== photo.bytes || sha256.digest("hex") !== photo.sha256.toLowerCase()) {
    await zip.drop();
    return { done: "damaged" };
  }
  await zip.keep();
  return { done: null };
}

/** 영상은 ZIP에 쓰기 전에 다 받으므로 잘라 낼 것이 없다. 받은 조각을 모아 SHA-256이 맞을 때만 준다. */
async function tryLiveVideo(
  sha256: IHasher,
  photoId: string,
  expected: string,
  options: OriginalOptions,
): Promise<Attempt<LiveVideo | ExcludedVideoReason>> {
  sha256.init();
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    for await (const chunk of originalChunks(photoId, options, "live_video")) {
      sha256.update(chunk);
      chunks.push(chunk);
      size += chunk.length;
    }
  } catch (error) {
    const problem = downloadProblem(error, options.signal);
    if (typeof problem !== "string" || problem === "retry") return problem;
    // 영상의 404 JSON은 사진이 지워졌거나 받는 사이에 라이브를 끈 것이다(api `live_video_not_found`).
    return { done: problem === "photo_not_found" ? "video_gone" : problem };
  }
  if (sha256.digest("hex") !== expected) return { done: "damaged" };
  const bytes = new Uint8Array(size);
  let at = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, at);
    at += chunk.length;
  }
  return { done: { bytes, sha256: expected } };
}
