/**
 * 올릴 사진마다 썸네일 두 장(긴 변 512px, 1600px JPEG)을 메모리에서 만든다. 원본은 읽기만 하고 디스크에 아무것도 쓰지 않는다.
 *
 *   형식           풀기                                 방향
 *   JPEG 등        sharp(작업 스레드)                    EXIF 방향 적용
 *   HEIC           heic-decode(작업 스레드)              libheif가 이미 적용. 한 번 더 하지 않는다
 *   AVIF           sharp(작업 스레드)                    libheif가 이미 적용
 *   RAW            exiftool이 꺼낸 내장 JPEG → sharp      JPEG 자신의 방향, 없으면 RAW의 방향(하나만)
 *   MOV, MP4       ffmpeg 첫 장(파이프) → sharp           ffmpeg가 적용
 *   RAW 짝의 RAW   짝 사진의 썸네일(앱의 `Thumbnails.picture`와 같음)
 *
 * 크기는 사진 정보(S2)의 돌린 뒤 크기에서 `fitInside`로 정한다(앱, 웹과 같은 반올림). 풀어 본 그림의 가로세로비가
 * 사진 정보와 다르면 못 만듦으로 둔다. 썸네일 키가 원본 해시라 한 번 올린 썸네일은 나중에 고쳐 올릴 수 없다(AGENTS.md 0-9).
 * 못 만든 파일은 회색 그림으로 대신하지 않고 이유와 함께 돌려준다.
 */
import { availableParallelism } from "node:os";
import { stat } from "node:fs/promises";
import { fitInside, THUMB_EDGES } from "../../../web/src/upload/fit.ts";
import type { DetectedFormat } from "../../../web/src/upload/format.ts";
import type { ExifReader, ImageParts } from "./exiftool.ts";
import { ffmpegPath, ffmpegProblem, type FrameReader, openFrameReader } from "./ffmpeg.ts";
import type { Outcome, Plan } from "./plan.ts";
import { ThumbPool, TIMED_OUT } from "./thumbPool.ts";
import type { Orientation, Size, WorkerSource, WorkerTask } from "./thumbRender.ts";

export type { Size };

/** 썸네일 한 쌍을 만들 일. */
export type ThumbJob = {
  /** 썸네일이 붙을 사진의 SHA-256(서버의 `thumbs/sm/{sha256}.jpg`). */
  sha256: string;
  /** 사진 정보의 돌린 뒤 크기. 썸네일 크기와 방향 확인의 기준이다. */
  width: number;
  height: number;
  /** 풀 파일. 보통은 그 사진이고, RAW 짝의 RAW면 짝 사진이다. */
  source: { path: string; size: number; mtimeMs: number; sha256: string; format: DetectedFormat };
};

export type ThumbResult =
  | {
      ok: true;
      sha256: string;
      sm: Buffer;
      lg: Buffer;
      smSize: Size;
      lgSize: Size;
      /** 영상 첫 장이 한 가지 색(까만 화면 등)이다. 올리되 보고에 센다. */
      uniform: boolean;
    }
  | { ok: false; sha256: string; reason: string };

/** 계획의 올릴 사진마다 썸네일 일. 라이브 영상은 사진의 썸네일을 쓰므로 따로 만들지 않는다. */
export function thumbJobs(plan: Plan): ThumbJob[] {
  const uploads = plan.outcomes.filter((o): o is Extract<Outcome, { status: "upload" }> => o.status === "upload");
  const byPath = new Map(uploads.map((o) => [o.path, o]));
  const jobs: ThumbJob[] = [];
  for (const o of uploads) {
    if (o.meta === undefined) continue;
    const from = o.meta.bundle?.role === "raw" ? byPath.get(o.meta.bundle.partnerPath) : o;
    if (from === undefined) throw new Error(`RAW 짝 사진이 계획에 없어요: ${o.meta.bundle?.partnerPath}`);
    jobs.push({
      sha256: o.sha256,
      width: o.meta.fields.width,
      height: o.meta.fields.height,
      source: { path: from.path, size: from.size, mtimeMs: from.mtimeMs, sha256: from.sha256, format: from.format },
    });
  }
  return jobs;
}

/** 썸네일 두 장의 크기. 사진 정보의 크기로 정한다(앱 `Thumbnails.make`: 푼 그림이 아니라 원본에서). */
export function thumbSizes(width: number, height: number): { sm: Size; lg: Size } {
  return { sm: fitInside(width, height, THUMB_EDGES.thumb_sm), lg: fitInside(width, height, THUMB_EDGES.thumb_lg) };
}

/**
 * 풀어 본 그림(`shape`, 줄였을 수 있음)과 사진 정보의 크기가 같은 모양인지. 사진 정보의 긴 변을 `shape`의 같은 변에 맞췄을 때
 * 짧은 변의 차이가 1% 또는 1.5px 안이면 같다고 본다. 90도 덜 돌았거나 더 돌았으면 크게 어긋난다.
 * 정사각형은 방향이 틀려도 가릴 수 없다.
 */
export function sameShape(shape: Size, expected: Size): boolean {
  const wide = expected.width >= expected.height;
  const [shapeLong, shapeShort] = wide ? [shape.width, shape.height] : [shape.height, shape.width];
  const [long, short] = wide ? [expected.width, expected.height] : [expected.height, expected.width];
  const want = (short * shapeLong) / long;
  return Math.abs(shapeShort - want) <= Math.max(1.5, want * 0.01);
}

/** 사진 파일을 통째로 읽어 해시를 확인하는 한도. 넘는 사진은 거의 없고, 넘으면 스레드 메모리가 모자랄 수 있다. */
export const MAX_PHOTO_BYTES = 1024 ** 3;

/** 큰 썸네일보다 이만큼 작은 RAW 미리보기는 쓰지 않는다. 키운 흐린 썸네일이 영원히 남는다. */
const PREVIEW_SLACK = 0.98;

export type ThumbnailerOptions = {
  /** 사진 정보 읽기(RAW 안의 JPEG, HEIC 색 프로필). 닫기는 부른 쪽이 한다. */
  exif: ExifReader;
  /** 동시에 만드는 수. 기본은 코어 수 - 1, 최대 4(설계 5.5). */
  concurrency?: number;
  /** 한 장을 기다리는 시간. 넘으면 그 파일만 못 만듦이다. */
  timeoutMs?: number;
  frames?: FrameReader;
  tasksPerWorker?: number;
  workerUrl?: URL;
  /** 시간 초과가 이만큼 쌓이면 멈춘다. 시험에서만 바꾼다. */
  maxTimeouts?: number;
  /** 해시를 확인할 ffmpeg. 시험에서만 바꾼다. */
  ffmpeg?: string;
};

export type Thumbnailer = {
  /** 썸네일 한 쌍. 실패도 `ok: false`로 돌려주고 거절하지 않는다. */
  make(job: ThumbJob): Promise<ThumbResult>;
  /** 스레드와 ffmpeg를 모두 내린다. */
  close(): Promise<void>;
  /** 더 만들지 않고 멈춘 까닭. 멈췄으면 부른 쪽이 알리고 다시 실행하라고 한다. 멈춘 뒤의 `make`는 모두 이 까닭으로 실패한다. */
  halted(): string | null;
  threadIds(): number[];
  pids(): number[];
};

/**
 * 시간 초과가 이만큼 잇달아 나면 멈춘다(사이에 하나라도 만들어지면 다시 센다). 스레드를 끝내도 sharp가 쓰던 libuv 스레드(기본 4개)는 끝나지 않는 계산을 계속 잡고 있어,
 * 쌓이면 그 뒤의 파일이 모두 줄을 서다 시간 초과가 된다. 새로 실행하면 풀린다.
 */
export const MAX_TIMEOUTS = 3;

export const defaultConcurrency = () => Math.max(1, Math.min(4, availableParallelism() - 1));

export function openThumbnailer(options: ThumbnailerOptions): Thumbnailer {
  const size = options.concurrency ?? defaultConcurrency();
  const timeoutMs = options.timeoutMs ?? 120_000;
  const frames = options.frames ?? openFrameReader({ timeoutMs });
  const pool = new ThumbPool({
    size,
    timeoutMs,
    ...(options.tasksPerWorker === undefined ? {} : { tasksPerWorker: options.tasksPerWorker }),
    ...(options.workerUrl === undefined ? {} : { workerUrl: options.workerUrl }),
  });
  // ffmpeg와 exiftool도 이 수만큼만 함께 돈다. 부른 쪽이 한꺼번에 많이 맡겨도 프로세스가 쌓이지 않는다.
  let free = size;
  const queue: (() => void)[] = [];
  const slot = async () => {
    if (free > 0) free--;
    else await new Promise<void>((resolve) => queue.push(resolve));
  };
  const release = () => {
    const next = queue.shift();
    if (next === undefined) free++;
    else next();
  };

  let halt: string | null = null;
  let timeouts = 0;
  // 영상을 처음 만날 때 한 번, 받은 ffmpeg가 고정해 둔 해시와 같은지 본다. 명령마다 입구에서 확인하는 것을 빠뜨려도 여기서 막는다.
  let ffmpegChecked: Promise<string | null> | undefined;
  const ffmpegReady = () =>
    (ffmpegChecked ??= (async () => ffmpegProblem(options.ffmpeg ?? ffmpegPath()))().catch((error: unknown) =>
      error instanceof Error ? error.message : String(error),
    ));

  const make = async (job: ThumbJob): Promise<ThumbResult> => {
    const fail = (reason: string): ThumbResult => ({ ok: false, sha256: job.sha256, reason });
    if (halt !== null) return fail(halt);
    const { source } = job;
    const unchanged = async () => {
      try {
        const now = await stat(source.path);
        return now.size === source.size && now.mtimeMs === source.mtimeMs;
      } catch {
        return false;
      }
    };
    if (!(await unchanged())) return fail("계획을 만든 뒤 파일이 바뀌었거나 없어졌어요");
    if (source.format.kind === "video") {
      const problem = await ffmpegReady();
      if (problem !== null) {
        halt ??= problem;
        return fail(problem);
      }
    }
    const sizes = thumbSizes(job.width, job.height);
    let task: WorkerTask;
    try {
      const prepared = await prepare(job, sizes, options.exif, frames);
      if (typeof prepared === "string") return fail(prepared);
      task = prepared;
    } catch (error) {
      return fail(error instanceof Error ? error.message : String(error));
    }
    const answer = await pool.run(task);
    if (!answer.ok) {
      if (answer.reason === TIMED_OUT && ++timeouts >= (options.maxTimeouts ?? MAX_TIMEOUTS)) {
        halt ??= `시간 초과가 ${timeouts}번 잇달아 나서 멈췄어요. 끝나지 않는 계산이 남아 뒤의 파일도 모두 밀리니, 명령을 다시 실행해 주세요`;
      }
      return fail(answer.reason);
    }
    // 하나라도 만들어지면 줄이 막히지 않았다는 뜻이라 센 것을 되돌린다. 느린 사진 몇 장으로 전체가 멈추지 않게 한다.
    timeouts = 0;
    // 내장 JPEG, 영상 첫 장은 원본을 따로 읽어 만들어서, 그사이 원본이 바뀌지 않았는지 한 번 더 본다.
    if (!(await unchanged())) return fail("썸네일을 만드는 동안 파일이 바뀌었어요");
    const expected = { width: job.width, height: job.height };
    if (!sameShape(answer.shape, expected)) {
      return fail(`썸네일 방향이나 크기가 달라요(풀어 본 그림 ${answer.decoded.width}×${answer.decoded.height}, 사진 정보 ${job.width}×${job.height})`);
    }
    if (source.format.format === "raw" && Math.max(answer.decoded.width, answer.decoded.height) < Math.max(sizes.lg.width, sizes.lg.height) * PREVIEW_SLACK) {
      return fail(`RAW 안의 미리보기가 작아요(${answer.decoded.width}×${answer.decoded.height}). 썸네일이 흐려져서 올리지 않아요`);
    }
    return { ok: true, sha256: job.sha256, sm: Buffer.from(answer.sm), lg: Buffer.from(answer.lg), smSize: sizes.sm, lgSize: sizes.lg, uniform: answer.uniform };
  };

  return {
    async make(job) {
      await slot();
      try {
        return await make(job);
      } finally {
        release();
      }
    },
    async close() {
      if (options.frames === undefined) frames.close();
      await pool.close();
    },
    halted: () => halt,
    threadIds: () => pool.threadIds(),
    pids: () => frames.pids(),
  };
}

/** 형식마다 작업 스레드에 넘길 것을 준비한다. 다른 프로그램(exiftool, ffmpeg)은 여기, 이 스레드에서만 띄운다. */
async function prepare(job: ThumbJob, sizes: { sm: Size; lg: Size }, exif: ExifReader, frames: FrameReader): Promise<WorkerTask | string> {
  const { source } = job;
  const task = (from: WorkerSource, orientation: Orientation, measureUniform = false): WorkerTask => ({ source: from, orientation, ...sizes, measureUniform });
  const file = { path: source.path, size: source.size, sha256: source.sha256 };
  switch (source.format.format) {
    case "jpeg":
    case "png":
    case "gif":
    case "webp":
    case "tiff":
    case "avif":
      if (source.size > MAX_PHOTO_BYTES) return "사진 파일이 1GB가 넘어 썸네일을 만들지 않았어요";
      // AVIF도 HEIF라 libheif가 돌린 그림을 준다. EXIF 방향을 한 번 더 적용하지 않는다(`photoSize`와 같은 규칙).
      return task({ kind: "file", ...file }, source.format.format === "avif" ? "none" : "auto");
    case "heif": {
      if (source.size > MAX_PHOTO_BYTES) return "사진 파일이 1GB가 넘어 썸네일을 만들지 않았어요";
      const color = heicColor(await exif.parts(source.path));
      if (typeof color === "object" && color !== null && "problem" in color) return color.problem;
      return task({ kind: "heic", ...file, icc: color }, "none");
    }
    case "raw": {
      const parts = await exif.parts(source.path);
      const preview = largest(parts.jpgFromRaw, parts.previewImage);
      if (preview === undefined) return "RAW 안에 미리보기 JPEG가 없어요";
      return task({ kind: "bytes", bytes: preview }, { raw: parts.orientation ?? null });
    }
    case "mov":
    case "mp4":
      return task({ kind: "bytes", bytes: await frames.frame(source.path) }, "none", true);
    default:
      return `${source.format.format.toUpperCase()}는 썸네일을 만들 수 없어요`;
  }
}

const largest = (...buffers: (Buffer | undefined)[]) =>
  buffers.reduce<Buffer | undefined>((best, buffer) => (buffer !== undefined && (best === undefined || buffer.length > best.length) ? buffer : best), undefined);

/**
 * HEIC의 색 공간. ICC 프로필이 있으면 그것을, 색 정보(nclx)만 있으면 번호로 정한다. 아이폰은 Display P3다.
 * 모르는 색 영역(BT.2020 HDR 등)은 sRGB로 보면 색이 바래서 거절한다.
 */
export function heicColor(parts: ImageParts): Uint8Array | "p3" | null | { problem: string } {
  if (parts.iccProfile !== undefined) return parts.iccProfile;
  const primaries = parts.colorPrimaries;
  // 1(BT.709), 2(적지 않음), 5와 6(BT.601, 일부 안드로이드)은 sRGB와 같거나 거의 같은 SDR 색 영역이라 sRGB로 본다.
  if (primaries === undefined || [1, 2, 5, 6].includes(primaries)) return null;
  if (primaries === 12) return "p3";
  return { problem: `이 HEIC의 색 영역(번호 ${primaries})은 썸네일로 바르게 옮길 수 없어요` };
}

/**
 * 썸네일에 쓰는 도구가 제대로 깔렸는지. 몇 시간 일한 뒤가 아니라 시작할 때 알기 쉬운 말로 알려 준다.
 * 문제가 없으면 빈 목록이다.
 */
export async function thumbToolProblems(): Promise<string[]> {
  const problems: string[] = [];
  for (const [name, label] of [["sharp", "sharp(사진 줄이기 도구)"], ["heic-decode", "heic-decode(HEIC 풀기 도구)"]] as const) {
    try {
      await import(name);
    } catch (error) {
      problems.push(`${label}를 불러오지 못했어요. scripts/bulk-upload에서 npm.cmd ci를 다시 해 주세요 (${error instanceof Error ? error.message.split("\n")[0] : error})`);
    }
  }
  try {
    const problem = await ffmpegProblem(ffmpegPath());
    if (problem !== null) problems.push(problem);
  } catch (error) {
    problems.push(error instanceof Error ? error.message : String(error));
  }
  return problems;
}
