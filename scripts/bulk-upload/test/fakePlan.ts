/**
 * 올리기 시험에 쓰는 계획. 가짜 파일을 디스크에 쓰고, 그 파일의 해시와 크기로 계획(사진 정보 포함)을 만든다.
 * 라이브 포토와 RAW 묶음은 실제 exiftool이 가짜 파일에서 짝 표지를 읽지 못해(설계 2.5) 사진 정보를 직접 적는다.
 * 실제 사진은 쓰지 않는다(AGENTS.md 0-8).
 */
import { createHash } from "node:crypto";
import { mkdir, readFile, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import type { DetectedFormat } from "../../../web/src/upload/format.ts";
import type { Meta } from "../src/metadata.ts";
import type { AppPath, Outcome, Plan, PlannedFile } from "../src/plan.ts";
import { bundleIdOf } from "../src/metadata.ts";
import type { ThumbJob, ThumbResult, Thumbnailer } from "../src/thumbs.ts";

export const JPEG: DetectedFormat = { format: "jpeg", mime: "image/jpeg", extension: "jpg", kind: "photo" };
export const MOV: DetectedFormat = { format: "mov", mime: "video/quicktime", extension: "mov", kind: "video" };
export const CR3: DetectedFormat = { format: "raw", mime: "image/x-canon-cr3", extension: "cr3", kind: "photo" };

/** 작은 실제 JPEG 끝에 글자를 붙여 내용만 다른 파일. */
export async function jpegBytes(tag: string): Promise<Buffer> {
  return Buffer.concat([await readFile(new URL("./fixtures/tiny.jpg", import.meta.url)), Buffer.from(tag)]);
}

/** 파일을 쓰고 계획의 한 줄로. `folder`는 앱 폴더(빈 배열이면 받은 편지함). */
export async function plannedFile(root: string, relative: string, bytes: Buffer, format: DetectedFormat, folder: AppPath): Promise<PlannedFile> {
  const full = path.join(root, relative);
  await mkdir(path.dirname(full), { recursive: true });
  await writeFile(full, bytes);
  const info = await stat(full);
  return {
    path: full,
    segments: relative.split(/[\\/]/),
    folder,
    size: info.size,
    mtimeMs: info.mtimeMs,
    format,
    sha256: createHash("sha256").update(bytes).digest("hex"),
    md5: createHash("md5").update(bytes).digest("hex"),
  };
}

/** 앱과 같은 사진 기록 값. 크기는 썸네일 방향 확인에 쓰지 않는 가짜 썸네일 시험이라 아무 값이나 된다. */
export function metaOf(file: PlannedFile, extra: Partial<Meta["fields"]> = {}): Meta {
  return {
    fields: {
      file_name: file.segments.at(-1)!,
      mime: file.format.mime,
      bytes: file.size,
      sha256: file.sha256,
      md5: file.md5,
      width: 40,
      height: 30,
      duration_ms: file.format.kind === "video" ? 1000 : null,
      kind: file.format.kind === "video" ? "video" : "photo",
      taken_at_original: "2026-10-02T05:30:00Z",
      tz_offset: 540,
      lat: null,
      lng: null,
      exif_json: null,
      source: "photo_library",
      source_asset_id: null,
      ...extra,
    },
    takenAtSource: "exif",
    tzSource: "file",
    locationSource: null,
  };
}

export type PlanEntry =
  | { kind: "photo"; file: PlannedFile }
  | { kind: "live"; photo: PlannedFile; video: PlannedFile }
  | { kind: "raw"; picture: PlannedFile; raw: PlannedFile };

/** 계획을 만든다. 순서는 넣은 순서다(실제 계획은 경로 이름순). */
export function planOf(root: string, entries: PlanEntry[]): Plan {
  const outcomes: Outcome[] = [];
  for (const entry of entries) {
    if (entry.kind === "photo") outcomes.push({ status: "upload", ...entry.file, meta: metaOf(entry.file) });
    else if (entry.kind === "live") {
      const { photo, video } = entry;
      const meta = metaOf(photo, { kind: "live", live_video: { sha256: video.sha256, bytes: video.size, md5: video.md5 } });
      meta.livePath = video.path;
      outcomes.push({ status: "upload", ...photo, meta }, { status: "live_video", ...video, photoPath: photo.path });
    } else {
      const { picture, raw } = entry;
      const id = bundleIdOf(picture.sha256, raw.sha256);
      const pictureMeta = metaOf(picture, { bundle_id: id, source_asset_id: `pc:${id}` });
      pictureMeta.bundle = { id, partnerPath: raw.path, role: "picture" };
      const rawMeta = metaOf(raw, { bundle_id: id, source_asset_id: `pc:${id}` });
      rawMeta.bundle = { id, partnerPath: picture.path, role: "raw" };
      outcomes.push({ status: "upload", ...picture, meta: pictureMeta }, { status: "upload", ...raw, folder: picture.folder, meta: rawMeta });
    }
  }
  return { root, inboxSources: [root], outcomes, folders: [] };
}

/** 썸네일 대신 내용(SHA-256)이 적힌 바이트를 주는 가짜. 서버에 올라간 썸네일이 어느 사진 것인지 시험이 읽어 본다. */
/** `halt`에 까닭을 넣으면 진짜 썸네일러가 멈춘 것처럼 그 뒤의 `make`가 모두 실패한다. */
export function fakeThumbnailer(): Thumbnailer & { made: string[]; fail: Set<string>; halt: string | null } {
  const made: string[] = [];
  const fail = new Set<string>();
  const thumbs = {
    made,
    fail,
    halt: null as string | null,
    async make(job: ThumbJob): Promise<ThumbResult> {
      made.push(job.sha256);
      if (thumbs.halt !== null) return { ok: false, sha256: job.sha256, reason: thumbs.halt };
      if (fail.has(job.sha256)) return { ok: false, sha256: job.sha256, reason: "가짜 실패" };
      const size = { width: 4, height: 3 };
      return { ok: true, sha256: job.sha256, sm: thumbBytes("sm", job), lg: thumbBytes("lg", job), smSize: size, lgSize: size, uniform: false };
    },
    async close() {},
    halted: () => thumbs.halt,
    threadIds: () => [],
    pids: () => [],
  };
  return thumbs;
}

/** 가짜 썸네일의 바이트. 어느 사진의 몇 번째 크기인지, 어느 파일로 만들었는지 적는다. */
export const thumbBytes = (size: "sm" | "lg", job: Pick<ThumbJob, "sha256" | "source">) => Buffer.from(`${size}:${job.sha256}:${job.source.sha256}`);
