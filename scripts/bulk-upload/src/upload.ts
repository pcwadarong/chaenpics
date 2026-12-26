/**
 * 견준 결과(`compare.ts`)에서 새로 올릴 사진을 앱과 같은 순서로 올린다. 서버가 멱등이라 끊겨도 다시 실행하면 남은 것만 한다.
 *
 *   사진 한 장(라이브 포토는 영상과 함께)
 *     1. 파일이 계획 때와 같은지 본다(크기, 고친 시각, SHA-256, md5). 다르면 올리지 않는다
 *     2. POST /uploads    ─ exists면 건너뜀(휴지통이면 목록에 남김). upload면 아직 없는 파일의 서명된 주소
 *     3. 썸네일 두 장을 메모리에서 만든다(주소가 있을 때만)
 *     4. R2로 보낸다(r2.ts) ─ 썸네일 작은 것, 큰 것, 원본, 라이브 영상 순. 412는 앞서 보낸 것이라 성공으로 본다
 *     5. 폴더가 없으면 만든다(POST /folders, 409면 목록을 다시 받아 그 폴더)
 *     6. POST /photos     ─ 서버가 R2의 원본 크기와 md5를 확인한 뒤 기록한다. 이 답을 받아야 올린 것으로 센다
 *
 * RAW 짝은 앱처럼 사진(JPEG, HEIC)을 먼저 기록하고 RAW를 기록한다. 사진이 기록되지 않으면 RAW는 보내지 않는다.
 * 사진만 기록되고 끊겨도 다음 실행에서 견주기가 RAW만 새로 올림으로 나눠 같은 묶음 번호로 이어 붙인다.
 *
 * 서버의 사진을 고치거나 옮기거나 되살리는 요청은 없다(`server.ts`의 `ROUTES`). 이미 있는 사진은 그대로 둔다.
 */
import { createHash } from "node:crypto";
import type { Comparison, Matched, ServerFolder } from "./compare.ts";
import type { AppPath, PlannedFile } from "./plan.ts";
import { type Payload, R2Error, sendToR2, type SignedTarget } from "./r2.ts";
import { type Client, readAll, ServerError, SignedOut, type WriteRoute } from "./server.ts";
import type { Source } from "./source.ts";
import type { Thumbnailer } from "./thumbs.ts";

/** 파일마다의 끝. 올림: 이번에 서버가 기록했다. 건너뜀: 올릴 필요가 없다. 남음: 올리지 못해 소유자가 보거나 다시 실행해야 한다. */
export type Bucket = "uploaded" | "skipped" | "left";
export type FileResult = {
  bucket: Bucket;
  reason: string;
  photoId?: string;
  /** 같은 명령을 다시 실행하면 이어서 될 수 있다(멈춤, 잠깐의 오류, 바뀐 파일). */
  retry?: boolean;
};

/** 왜 멈췄나. user: Ctrl+C. server: 서버 오류가 이어짐(무료 한도일 수 있음). login: 다시 로그인하지 못함. fatal: 이어 가면 안 되는 오류. */
export type Halt = { reason: "user" | "server" | "login" | "fatal"; message: string };

class Halted extends Error {}

/** 서버의 답 모양이 예상과 다르다. 사진마다 되풀이될 수 있어 멈춘다. */
class BadAnswer extends Error {}

/** 한 요청을 몇 번까지 보내나(처음 포함). 그래도 안 되면 그 요청은 실패다. */
export const ATTEMPTS = 3;
/** 다시 보내도 안 된 요청이 연달아 이만큼이면 새 일을 멈춘다(설계 5.6). */
export const FAILURES_TO_HALT = 3;
/** 같은 까닭의 거절(다시 보내도 같은 답)이 사진마다 연달아 이만큼이면 멈춘다. 서버 규칙이 바뀌어 모두 거절될 때 끝까지 헛돌지 않게. */
export const REFUSALS_TO_HALT = 20;
/** 동시에 올리는 사진 수. 집 회선은 연결 2~4개면 다 찬다(설계 5.5). */
export const LANES = 4;

/** 서버의 사진 한 장 가운데 여기서 보는 칸. */
type PhotoAnswer = { id: string; deleted_at: string | null; bundle_id: string | null; live_video_key: string | null };

/** 사진 한 장의 끝. 라이브 영상이 사진과 다르게 끝나면(서버에 영상 없이 있음 등) `live`에 따로 둔다. */
type ItemResult = FileResult & { live?: FileResult };

/** 기록 한 번. 라이브 포토는 영상 파일이 함께다. 썸네일은 `thumbFrom`(RAW면 짝 사진)으로 만든다. */
type Item = { matched: Matched; live: PlannedFile | undefined; thumbFrom: PlannedFile };

/** 함께 끝나야 하는 기록. 보통은 하나, RAW 짝은 [사진, RAW]. */
export type Unit = Item[];

/** 새로 올릴 사진을 기록 순서대로 묶는다. RAW는 짝 사진도 새로 올리면 그 뒤에 붙고, 짝이 이미 서버에 있으면 혼자다. */
export function uploadUnits(c: Comparison): Unit[] {
  const byPath = new Map(c.matched.map((m) => [m.outcome.path, m]));
  const lives = new Map<string, PlannedFile>();
  for (const o of c.plan.outcomes) if (o.status === "live_video") lives.set(o.photoPath, o);
  const item = (m: Matched): Item => {
    const partner = m.meta.bundle?.role === "raw" ? byPath.get(m.meta.bundle.partnerPath) : undefined;
    if (m.meta.bundle?.role === "raw" && partner === undefined) throw new Error(`RAW 짝 사진이 계획에 없어요: ${m.meta.bundle.partnerPath}`);
    const live = m.meta.fields.live_video === undefined ? undefined : lives.get(m.outcome.path);
    if (m.meta.fields.live_video !== undefined && live === undefined) throw new Error(`라이브 영상이 계획에 없어요: ${m.outcome.path}`);
    return { matched: m, live, thumbFrom: partner?.outcome ?? m.outcome };
  };
  const units: Unit[] = [];
  for (const m of c.matched) {
    if (m.verdict !== "new") continue;
    const bundle = m.meta.bundle;
    if (bundle?.role === "raw" && byPath.get(bundle.partnerPath)?.verdict === "new") continue;
    const partner = bundle?.role === "picture" ? byPath.get(bundle.partnerPath) : undefined;
    units.push(partner?.verdict === "new" ? [item(m), item(partner)] : [item(m)]);
  }
  return units;
}

export type Progress = {
  /** 끝난 사진(올림, 건너뜀, 남음 모두) 수와 전체. */
  done: number;
  total: number;
  uploaded: number;
  /** 끝난 사진의 바이트(라이브 영상 포함)와 전체. 남은 시간을 어림하는 데 쓴다. */
  doneBytes: number;
  totalBytes: number;
};

export type UploadOptions = {
  comparison: Comparison;
  /** 지금 쓰는 로그인. 401이 나면 `renew`로 바꾼다. */
  client(): Client;
  /** 로그인 값을 다시 받는다. 받지 못하면 `null`. 한 번에 하나만 묻는다. */
  renew(): Promise<Client | null>;
  thumbs: Thumbnailer;
  source: Source;
  readStream(file: string): Promise<{ body: ReadableStream<Uint8Array>; close(): Promise<void> }>;
  lanes?: number;
  /** 다시 보내기 전에 기다리는 시간. 시험은 짧게 준다. */
  retryDelayMs?: (attempt: number, retryAfterMs: number | null) => number;
  onProgress?: (progress: Progress) => void;
  /** Ctrl+C를 받았는지. 받았으면 하던 사진은 끝내고 새 사진은 시작하지 않는다. */
  stopRequested?: () => boolean;
};

export type UploadRun = {
  /** 새로 올릴 사진(과 라이브 영상) 파일마다의 끝. 계획 경로로 찾는다. */
  results: Map<string, FileResult>;
  halt: Halt | null;
  /** 짝 가운데 하나만 기록되고 끝난 묶음 수. 다시 실행하면 나머지를 이어서 올린다. */
  halfPairs: number;
};

/** 기본 대기: 2초, 8초. 서버가 기다리라고 하면 그만큼(최대 1분). */
const defaultDelay = (attempt: number, retryAfterMs: number | null) => (retryAfterMs !== null ? Math.min(retryAfterMs, 60_000) : 2_000 * 4 ** (attempt - 1));
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null;
const isTarget = (value: unknown): value is SignedTarget =>
  isObject(value) && typeof value.method === "string" && typeof value.url === "string" && isObject(value.headers) && Object.values(value.headers).every((v) => typeof v === "string");
function asPhoto(value: unknown): PhotoAnswer | null {
  if (!isObject(value) || typeof value.id !== "string") return null;
  const nullable = (v: unknown) => (typeof v === "string" ? v : null);
  return { id: value.id, deleted_at: nullable(value.deleted_at), bundle_id: nullable(value.bundle_id), live_video_key: nullable(value.live_video_key) };
}

/** 계획 파일의 크기, 고친 시각, SHA-256, md5가 지금과 같은지. 다르면 이유. 읽는 동안 바뀌어도 잡게 다 읽은 뒤 한 번 더 본다. */
async function changedSince(source: Source, file: PlannedFile): Promise<string | null> {
  const same = async () => {
    const now = await source.stat(file.path);
    return now.size === file.size && now.mtimeMs === file.mtimeMs;
  };
  try {
    if (!(await same())) return "계획을 만든 뒤 파일의 크기나 고친 시각이 바뀌었어요";
    const sha256 = createHash("sha256");
    const md5 = createHash("md5");
    await source.read(file.path, (chunk) => {
      sha256.update(chunk);
      md5.update(chunk);
    });
    if (sha256.digest("hex") !== file.sha256 || md5.digest("hex") !== file.md5) return "계획을 만든 뒤 파일 내용이 바뀌었어요";
    if (!(await same())) return "확인하는 동안 파일이 바뀌었어요";
    return null;
  } catch {
    return "파일을 읽지 못했어요(옮겼거나 지웠을 수 있어요)";
  }
}

/** 서버의 라이브 영상 키. `api/src/storage.ts`의 `liveVideoKey`와 같다. */
const liveVideoKey = (sha256: string) => `live/${sha256}.mov`;

/**
 * 이미 서버에 있는 사진(올리는 사이에 생겼거나 이번 실행이 기록했는데 답을 못 받은 것)의 끝.
 * 서버가 영상 없이(또는 다른 영상과) 갖고 있으면 영상은 올리지 않았으니 못 올림이다. 견주기의 `live_without_video`와 같은 셈.
 * 묶음 번호가 다르면 RAW 묶음이 되지 않은 것이라 사진을 남겨 뒤 RAW를 보내지 않는다(혼자인 묶음이 생기지 않게).
 */
function alreadyThere(item: Item, photo: PhotoAnswer): ItemResult {
  const fields = item.matched.meta.fields;
  if (photo.deleted_at !== null) return { bucket: "left", reason: "휴지통에 있어요(올리는 사이에 휴지통으로 갔어요). 되살리려면 앱의 휴지통에서", photoId: photo.id };
  if (fields.bundle_id !== undefined && photo.bundle_id !== fields.bundle_id) {
    return { bucket: "left", reason: "RAW 묶음으로 기록되지 않았어요(같은 사진이 묶음 없이 이미 있어요)", photoId: photo.id };
  }
  const result: ItemResult = { bucket: "skipped", reason: "이미 서버에 있어요(올리는 사이에 생겼거나 이번 실행이 올렸을 수 있어요)", photoId: photo.id };
  if (fields.live_video !== undefined && photo.live_video_key !== liveVideoKey(fields.live_video.sha256)) {
    const how = photo.live_video_key === null ? "영상 없이" : "다른 영상과 묶여";
    result.live = { bucket: "left", reason: `사진이 ${how} 이미 서버에 있어 라이브 영상은 올리지 않았어요`, photoId: photo.id };
  }
  return result;
}

const CHANGED_HINT = ". 다시 실행하면 새로 훑어 지금 파일로 올려요";
const RETRY_HINT = ". 같은 명령을 다시 실행하면 이어서 해요";

export async function runUpload(options: UploadOptions): Promise<UploadRun> {
  const { comparison: c, source, thumbs } = options;
  const delay = options.retryDelayMs ?? defaultDelay;
  const results = new Map<string, FileResult>();
  let halt: Halt | null = null;
  /**
   * 다시 보내도 안 된 요청 수. 사진 기록(POST /photos)이 받아들여졌을 때만 0으로 되돌린다.
   * 주소 받기나 R2가 될 때 되돌리면, 기록만 계속 실패할 때(D1 한도) 멈추지 않고 기록 못 할 원본을 계속 보낸다.
   * 이미 있음으로 끝난 사진도 기록이 되는지는 알려 주지 않아 되돌리지 않는다.
   */
  let failures = 0;
  let renewing: Promise<Client | null> | null = null;
  let halfPairs = 0;

  const stopWith = (next: Halt) => {
    halt ??= next;
  };

  /** 로그인 값을 다시 받는다. 여러 lane이 함께 기다려도 한 번만 묻는다. 받지 못하면 멈춘다. */
  async function renewOrHalt(): Promise<void> {
    renewing ??= options.renew().finally(() => (renewing = null));
    if ((await renewing) === null) {
      stopWith({ reason: "login", message: "다시 로그인하지 못해 멈췄어요" });
      throw new Halted();
    }
  }

  /** 서버에 한 번 묻는다. 401이면 다시 로그인하고, 잠깐의 오류면 몇 번 더 보낸다. */
  async function api(route: WriteRoute, body: unknown): Promise<{ status: number; body: unknown }> {
    for (let attempt = 1; ; attempt++) {
      // Ctrl+C는 하던 사진을 끝내게 둔다. 서버가 계속 실패하거나 로그인이 끊겼으면 새 요청을 보내지 않는다.
      if (halt !== null && halt.reason !== "user") throw new Halted();
      const client = options.client();
      try {
        return await client.send(route, body);
      } catch (error) {
        if (error instanceof SignedOut) {
          await renewOrHalt();
          attempt = 0;
          continue;
        }
        if (error instanceof ServerError && error.temporary) {
          if (attempt < ATTEMPTS) {
            await sleep(delay(attempt, error.retryAfterMs));
            continue;
          }
          gaveUp(error.message);
        }
        if (error instanceof ServerError && error.code === "origin_mismatch") {
          stopWith({ reason: "fatal", message: "서버가 이 주소에서 온 쓰기를 받지 않았어요(origin_mismatch). --server에는 웹 뷰어 주소 끝에 /api를 붙여 넣어 주세요" });
          throw new Halted();
        }
        throw error;
      }
    }
  }

  function gaveUp(message: string) {
    failures++;
    if (failures >= FAILURES_TO_HALT) {
      stopWith({
        reason: "server",
        message: `서버나 R2에 보낸 요청이 연달아 ${FAILURES_TO_HALT}번 실패해 멈췄어요(마지막: ${message}). 인터넷이 끊겼거나 Cloudflare 무료 한도에 걸렸을 수 있어요. 무료 한도는 한국 시간 오전 9시에 풀려요`,
      });
    }
  }

  /** R2로 한 파일. 잠깐의 오류면 몇 번 더 보낸다. 만료, 바뀜, 거절은 부른 쪽이 정한다. */
  async function toR2(target: SignedTarget, payload: Payload): Promise<void> {
    for (let attempt = 1; ; attempt++) {
      // 멈춘 뒤에는 R2로 더 보내지 않는다. 기록하지 못할 원본이 30일 잠긴 채 쌓이지 않게.
      if (halt !== null && halt.reason !== "user") throw new Halted();
      try {
        await sendToR2(target, payload, options.client().server);
        return;
      } catch (error) {
        if (!(error instanceof R2Error) || error.failure !== "temporary") throw error;
        if (attempt < ATTEMPTS) {
          await sleep(delay(attempt, null));
          continue;
        }
        gaveUp(error.message);
        throw error;
      }
    }
  }

  // ── 폴더 ──
  /** 폴더 목록을 다시 받는다. 목록 읽기도 로그인이 끊기면 다시 받고 한 번 더 읽는다. */
  async function readFolders() {
    for (;;) {
      if (halt !== null && halt.reason !== "user") throw new Halted();
      try {
        return await readAll(options.client(), "GET /folders");
      } catch (error) {
        if (!(error instanceof SignedOut)) throw error;
        await renewOrHalt();
      }
    }
  }
  const children = new Map<string, Map<string, string>>();
  const learn = (folders: readonly ServerFolder[]) => {
    for (const f of folders) {
      const parent = f.parent_id ?? "";
      children.set(parent, (children.get(parent) ?? new Map<string, string>()).set(f.name, f.id));
    }
  };
  learn(c.snapshot.folders);
  const making = new Map<string, Promise<string> | undefined>();
  /** 앱 폴더의 서버 id. 없으면 위에서부터 만든다. 같은 폴더를 여러 사진이 함께 기다려도 한 번만 만든다. */
  function folderId(names: AppPath): Promise<string> {
    if (names.length === 0) return Promise.resolve(c.snapshot.inboxId);
    const key = JSON.stringify(names);
    let pending = making.get(key);
    if (pending === undefined) {
      pending = (async () => {
        const parent = names.length === 1 ? null : await folderId(names.slice(0, -1));
        const name = names.at(-1)!;
        const known = children.get(parent ?? "")?.get(name);
        if (known !== undefined) return known;
        try {
          const created = await api("POST /folders", { name, parent_id: parent });
          const id = isObject(created.body) && typeof created.body.id === "string" ? created.body.id : null;
          if (id === null) throw new BadAnswer("서버가 만든 폴더의 id를 주지 않았어요");
          learn([{ id, parent_id: parent, name }]);
          return id;
        } catch (error) {
          // 앞선 실행이나 폰이 같은 이름으로 먼저 만들었다. 목록을 다시 받아 그 폴더에 넣는다.
          if (!(error instanceof ServerError && error.code === "folder_name_taken")) throw error;
          learn((await readFolders()).items as ServerFolder[]);
          const found = children.get(parent ?? "")?.get(name);
          if (found === undefined) throw new ServerError(`폴더 "${name}"이 있다는데 목록에서 찾지 못했어요`);
          return found;
        }
      })();
      // 실패한 약속을 남겨 두면 같은 폴더의 다음 사진이 다시 해 보지 못한다.
      pending.catch(() => making.set(key, undefined));
      making.set(key, pending);
    }
    return pending;
  }

  // ── 사진 한 장 ──
  const fileOf = (path: string, size: number) => ({ bytes: size, stream: () => options.readStream(path) }) satisfies Payload;
  const bufferOf = (bytes: Buffer): Payload => ({ bytes: bytes.length, stream: async () => ({ body: bytes, close: async () => {} }) });

  async function uploadItem(item: Item): Promise<ItemResult> {
    const { outcome, meta } = item.matched;
    const files = [outcome, ...(item.live === undefined ? [] : [item.live]), ...(item.thumbFrom === outcome ? [] : [item.thumbFrom])];
    for (const file of files) {
      const changed = await changedSince(source, file);
      if (changed !== null) return { bucket: "left", reason: `${changed}${file === outcome ? "" : `(${file.path})`}${CHANGED_HINT}`, retry: true };
    }

    const fields = meta.fields;
    // 주소를 받은 뒤 만료되거나(하루), 서버가 아직 다 오지 않았다고 하면(upload_incomplete) 주소부터 다시 받는다.
    for (let round = 1; round <= ATTEMPTS; round++) {
      const issued = await api("POST /uploads", {
        sha256: outcome.sha256,
        file_name: fields.file_name,
        ...(fields.live_video === undefined ? {} : { live_video_sha256: fields.live_video.sha256 }),
      });
      const answer = issued.body;
      if (isObject(answer) && answer.status === "exists") {
        const photo = asPhoto(answer.photo);
        if (photo === null) throw new BadAnswer("서버의 답 모양이 예상과 달라요(POST /uploads)");
        return alreadyThere(item, photo);
      }
      const uploads = isObject(answer) && answer.status === "upload" && isObject(answer.uploads) ? answer.uploads : null;
      const target = (name: string): SignedTarget | null => {
        const value = uploads?.[name];
        if (value === null || value === undefined) return null;
        if (!isTarget(value)) throw new BadAnswer("서버가 준 올릴 주소의 모양이 예상과 달라요");
        return value;
      };
      if (uploads === null) throw new BadAnswer("서버의 답 모양이 예상과 달라요(POST /uploads)");

      const sends: [SignedTarget, () => Promise<Payload>][] = [];
      const sm = target("thumb_sm");
      const lg = target("thumb_lg");
      if (sm !== null || lg !== null) {
        const made = await thumbs.make({
          sha256: outcome.sha256,
          width: fields.width,
          height: fields.height,
          source: { path: item.thumbFrom.path, size: item.thumbFrom.size, mtimeMs: item.thumbFrom.mtimeMs, sha256: item.thumbFrom.sha256, format: item.thumbFrom.format },
        });
        if (!made.ok) {
          // 썸네일러가 멈췄으면(ffmpeg가 없어짐, 시간 초과가 잇달음) 뒤의 사진도 모두 같은 까닭으로 실패한다. 새 일을 멈춘다.
          const halted = thumbs.halted();
          if (halted !== null) {
            stopWith({ reason: "fatal", message: `썸네일을 더 만들 수 없어 멈췄어요: ${halted}` });
            return { bucket: "left", reason: `썸네일을 만들지 못했어요: ${made.reason}${RETRY_HINT}`, retry: true };
          }
          return { bucket: "left", reason: `썸네일을 만들지 못했어요: ${made.reason}` };
        }
        if (sm !== null) sends.push([sm, async () => bufferOf(made.sm)]);
        if (lg !== null) sends.push([lg, async () => bufferOf(made.lg)]);
      }
      const original = target("original");
      if (original !== null) sends.push([original, async () => fileOf(outcome.path, outcome.size)]);
      const video = target("live_video");
      if (video !== null) {
        if (item.live === undefined) throw new BadAnswer("라이브 영상이 아닌데 서버가 영상 주소를 줬어요");
        sends.push([video, async () => fileOf(item.live!.path, item.live!.size)]);
      }

      let expired = false;
      for (const [signed, payload] of sends) {
        try {
          await toR2(signed, await payload());
        } catch (error) {
          if (!(error instanceof R2Error)) throw error;
          if (error.failure === "expired") {
            expired = true;
            break;
          }
          if (error.failure === "changed") return { bucket: "left", reason: `${error.message}${CHANGED_HINT}`, retry: true };
          if (error.failure === "temporary") return { bucket: "left", reason: `${error.message}${RETRY_HINT}`, retry: true };
          return { bucket: "left", reason: error.message };
        }
      }
      if (expired) continue;

      const recorded = await record(item, await folderId(outcome.folder));
      if (recorded !== "again") return recorded;
    }
    return { bucket: "left", reason: `올릴 주소를 ${ATTEMPTS}번 다시 받아도 끝나지 않았어요${RETRY_HINT}`, retry: true };
  }

  /** 기록이 받아들여졌다. 서버와 R2가 끝까지 되는 것이라 두 셈을 처음부터 센다. */
  function recordWorks() {
    failures = 0;
    refused = { code: "", count: 0 };
  }

  /** POST /photos. 서버가 받았다고 답해야 올린 것이다. R2에 아직 다 오지 않았다고 하면 "again". */
  async function record(item: Item, folder: string): Promise<ItemResult | "again"> {
    const { fields } = item.matched.meta;
    let answer: { status: number; body: unknown };
    try {
      answer = await api("POST /photos", {
        ...fields,
        folder_id: folder,
        favorite: false,
        film_stock: null,
        roll_no: null,
        taken_at_override: null,
        location_override: null,
        place_name: null,
      });
    } catch (error) {
      if (error instanceof ServerError && error.code === "upload_incomplete") return "again";
      throw error;
    }
    const photo = asPhoto(answer.body);
    if (photo === null) throw new BadAnswer("서버의 답 모양이 예상과 달라요(POST /photos)");
    recordWorks();
    if (answer.status === 201 && (fields.bundle_id === undefined || photo.bundle_id === fields.bundle_id)) return { bucket: "uploaded", reason: "올림", photoId: photo.id };
    return alreadyThere(item, photo);
  }

  // ── 묶음과 차례 ──
  const units = uploadUnits(c);
  const itemBytes = (item: Item) => item.matched.outcome.size + (item.live?.size ?? 0);
  const progress: Progress = { done: 0, total: 0, uploaded: 0, doneBytes: 0, totalBytes: 0 };
  for (const unit of units) for (const item of unit) (progress.total++, (progress.totalBytes += itemBytes(item)));

  const settle = (item: Item, { live, ...result }: ItemResult) => {
    results.set(item.matched.outcome.path, result);
    if (item.live !== undefined) results.set(item.live.path, live ?? { ...result, reason: result.bucket === "uploaded" ? "올림(라이브 영상)" : result.reason });
    progress.done++;
    progress.doneBytes += itemBytes(item);
    if (result.bucket === "uploaded") progress.uploaded++;
  };

  /** 연달아 같은 까닭으로 거절된 사진 수. 다른 까닭이 나오거나 기록이 받아들여지면 처음부터 센다. */
  let refused = { code: "", count: 0 };
  function countRefusal(error: ServerError) {
    if (error.temporary) return;
    const code = error.code ?? `${error.status ?? ""}`;
    refused = refused.code === code ? { code, count: refused.count + 1 } : { code, count: 1 };
    if (refused.count >= REFUSALS_TO_HALT) {
      stopWith({ reason: "fatal", message: `서버가 사진 ${REFUSALS_TO_HALT}장을 연달아 같은 까닭(${code}: ${error.message})으로 받지 않아 멈췄어요. 서버가 바뀌었을 수 있어요` });
    }
  }

  async function runUnit(unit: Unit) {
    let recorded = 0;
    for (const [index, item] of unit.entries()) {
      let result: ItemResult;
      try {
        result = await uploadItem(item);
      } catch (error) {
        if (error instanceof Halted) result = { bucket: "left", reason: `멈춰서 끝내지 못했어요${RETRY_HINT}`, retry: true };
        else if (error instanceof ServerError) {
          result = refusal(error);
          countRefusal(error);
        }
        else {
          // 모양이 다른 답이나 예상하지 못한 오류는 사진마다 되풀이될 수 있어 멈춘다. 이미 기록된 것은 서버에 그대로 있다.
          stopWith({ reason: "fatal", message: error instanceof Error ? error.message : String(error) });
          result = { bucket: "left", reason: `멈춰서 끝내지 못했어요${RETRY_HINT}`, retry: true };
        }
      }
      settle(item, result);
      if (result.bucket !== "left") {
        recorded++;
        continue;
      }
      // 짝의 앞이 안 되면 뒤는 보내지 않는다. RAW만 묶음 번호로 기록되면 사진이 없는 묶음이 된다.
      for (const rest of unit.slice(index + 1)) {
        settle(rest, { bucket: "left", reason: `짝(${item.matched.outcome.path})이 먼저 올라가지 못해 미뤘어요`, retry: result.retry ?? false });
      }
      break;
    }
    if (unit.length > 1 && recorded > 0 && recorded < unit.length) halfPairs++;
    options.onProgress?.({ ...progress });
  }

  let next = 0;
  const lane = async () => {
    for (;;) {
      if (options.stopRequested?.() === true) stopWith({ reason: "user", message: "Ctrl+C로 멈췄어요" });
      if (halt !== null || next >= units.length) return;
      await runUnit(units[next++]!);
    }
  };
  await Promise.all(Array.from({ length: Math.max(1, Math.min(options.lanes ?? LANES, units.length)) }, lane));
  for (const unit of units.slice(next)) {
    for (const item of unit) settle(item, { bucket: "left", reason: `멈춰서 아직 올리지 않았어요${RETRY_HINT}`, retry: true });
  }
  return { results, halt, halfPairs };
}

/** 다시 보내도 같은 서버의 거절을 사진의 끝으로. 잠깐의 오류(5xx, 429, 끊김)는 다시 실행하면 이어진다. */
function refusal(error: ServerError): FileResult {
  if (error.temporary) return { bucket: "left", reason: `${error.message}${RETRY_HINT}`, retry: true };
  switch (error.code) {
    case "photo_purging":
    case "live_video_purging":
      return { bucket: "left", reason: `휴지통 비우기가 같은 사진(영상)을 지우는 중이에요${RETRY_HINT}`, retry: true };
    case "live_video_not_recorded":
      return { bucket: "left", reason: "같은 사진이 영상 없이 이미 서버에 있어요. 영상은 올리지 않았어요" };
    case "live_video_erased":
      return { bucket: "left", reason: "같은 사진의 라이브 영상을 앱에서 꺼 지웠어요. 영상은 올리지 않았어요" };
    case "original_mismatch":
    case "live_video_mismatch":
      return { bucket: "left", reason: "R2에 있는 같은 이름의 파일이 이 파일과 달라요. 기록하지 않았어요" };
    case "bundle_mismatch":
      return { bucket: "left", reason: "RAW 묶음 번호를 다른 출처의 사진이 쓰고 있어 기록하지 않았어요" };
    default:
      return { bucket: "left", reason: error.message };
  }
}
