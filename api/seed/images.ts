import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { SeedableBucket } from "../src/env.ts";
import { library } from "./library.ts";

type MockPhoto = {
  id: string;
  r2_key: string;
  mime: string;
  kind: string;
  width: number;
  height: number;
  duration_ms: number | null;
};

/** 만든 사진 한 장의 DB 값. 이 값을 DB에 넣어야 서버가 알려주는 해시와 크기가 R2의 파일과 같다. */
export type PhotoPatch = Record<"sha256" | "bytes" | "r2_key" | "thumb_sm_key" | "thumb_lg_key", string | number> & {
  live_video_key?: string;
  raw_key?: string;
  raw_bytes?: number;
};

export type MockImages = {
  /** 사진 id마다 DB에 넣을 값 */
  patches: Map<string, PhotoPatch>;
  /** 로컬 R2에 넣은 파일 수. 이미 있는 키는 덮어쓰지 않는다. */
  upload: (bucket: SeedableBucket) => Promise<number>;
};

/** iOS의 `MockPhotoRepository.palette`와 같은 순서라서, 같은 사진은 앱의 목데이터와 같은 색이다. */
const PALETTE = [
  0x5db8bc, 0xe8d9c4, 0xa7c4b5, 0xd8b48c, 0x6e9fa3, 0xe9d9a8, 0xc9e7e8, 0xc8a58a, 0xb9c7a4, 0xf0d2b4, 0x8fb7ba,
];

/** 썸네일의 긴 변(docs/PLAN.md 업로드 흐름). */
const THUMB_SM_EDGE = 512;
const THUMB_LG_EDGE = 1600;

/** 라이브 포토의 목 영상. 길이는 실제 라이브 포토쯤이고 크기는 작게 둔다. */
const LIVE_VIDEO_WIDTH = 160;
const LIVE_VIDEO_DURATION_MS = 1500;

/**
 * RAW와 함께 찍은 목 사진. 목데이터(`library.json`)는 앱과 함께 쓰는 파일이라 표시를 더하지 않고 여기서 고른다.
 * 목 RAW는 RAW를 만들 도구가 없어 TIFF를 `.dng`로 둔다(DNG도 TIFF 구조다). 크기는 작게 둔다.
 */
export const RAW_PHOTO_IDS = ["photo-06"];
const RAW_WIDTH = 400;

type Role = "original" | "thumb_sm" | "thumb_lg" | "live_video" | "raw";

type Job = { photoId: string; role: Role; mime: string; width: number; height: number; color: number; durationMs: number | null; tag: string };

/** 사진마다 원본, 썸네일 두 장, 라이브 포토면 영상, RAW와 함께 찍었으면 RAW. 크기, 비율, 형식, 동영상 길이는 목데이터의 값이다. */
function jobsFor(photos: MockPhoto[]): Job[] {
  return photos.flatMap((photo) => {
    const color = PALETTE[library.photos!.findIndex(({ id }) => id === photo.id) % PALETTE.length]!;
    const job = (role: Role, mime: string, width: number, height: number, durationMs: number | null): Job => ({
      photoId: photo.id, role, mime, width, height, color, durationMs,
      // 같은 색과 크기여도 파일마다 바이트가 달라야 해시가 겹치지 않는다(photos.sha256과 r2_key는 UNIQUE).
      tag: `chaenpics mock ${photo.id} ${role}`,
    });
    const thumb = (role: Role, edge: number) => {
      const scale = edge / Math.max(photo.width, photo.height);
      return job(role, "image/jpeg", Math.round(photo.width * scale), Math.round(photo.height * scale), null);
    };
    const live = photo.kind === "live"
      ? [job("live_video", "video/quicktime", LIVE_VIDEO_WIDTH, 2 * Math.round((LIVE_VIDEO_WIDTH * photo.height) / photo.width / 2), LIVE_VIDEO_DURATION_MS)]
      : [];
    const raw = RAW_PHOTO_IDS.includes(photo.id)
      ? [job("raw", "image/x-adobe-dng", RAW_WIDTH, Math.round((RAW_WIDTH * photo.height) / photo.width), null)]
      : [];
    return [
      job("original", photo.mime, photo.width, photo.height, photo.duration_ms),
      thumb("thumb_sm", THUMB_SM_EDGE),
      thumb("thumb_lg", THUMB_LG_EDGE),
      ...live,
      ...raw,
    ];
  });
}

const sha256 = (bytes: Buffer) => createHash("sha256").update(bytes).digest("hex");

/**
 * DB에 아직 없는 목데이터 사진의 파일을 만든다. 만든 바이트의 해시로 DB의 `sha256`, `bytes`와 R2 키를 정한다.
 * 목데이터의 해시는 지어낸 값이라 파일과 맞지 않고, 동영상은 실행마다 바이트가 다르다(mov에 만든 시각이 든다).
 * 그래서 파일마다 정해 둔 값으로 만들 수 없고, 만든 뒤에 값을 정한다. 이미 있는 사진은 건드리지 않는다.
 */
export async function makeMockImages(db: D1Database): Promise<MockImages> {
  const { results } = await db.prepare("SELECT id FROM photos").all<{ id: string }>();
  const known = new Set(results.map(({ id }) => id));
  const photos = (library.photos as MockPhoto[]).filter(({ id }) => !known.has(id));
  const patches = new Map<string, PhotoPatch>();
  const files: { key: string; bytes: Buffer }[] = [];
  if (photos.length === 0) return { patches, upload: async () => 0 };

  const directory = mkdtempSync(join(tmpdir(), "chaenpics-seed-"));
  try {
    const jobs = jobsFor(photos).map((job, index) => ({ ...job, path: join(directory, `${index}.${job.mime === "image/jpeg" ? "jpg" : job.mime.split("/")[1]}`) }));
    const { status, error } = spawnSync("swift", [join(import.meta.dirname, "images.swift")], {
      input: JSON.stringify(jobs),
      stdio: ["pipe", "inherit", "inherit"],
    });
    if (status !== 0) {
      throw new Error("목데이터 이미지를 만들지 못했다. macOS와 Xcode의 swift 명령이 필요하다.", { cause: error });
    }
    const made = new Map(jobs.map((job) => [`${job.photoId} ${job.role}`, readFileSync(job.path)]));
    for (const { id, r2_key } of photos) {
      const original = made.get(`${id} original`)!;
      const hash = sha256(original);
      // 썸네일 키는 원본의 해시를 쓴다(src/storage.ts). 영상 키는 영상 자신의 해시다.
      const patch: PhotoPatch = {
        sha256: hash,
        bytes: original.length,
        r2_key: `originals/${hash}.${r2_key.split(".").at(-1)}`,
        thumb_sm_key: `thumbs/sm/${hash}.jpg`,
        thumb_lg_key: `thumbs/lg/${hash}.jpg`,
      };
      files.push(
        { key: patch.r2_key as string, bytes: original },
        { key: patch.thumb_sm_key as string, bytes: made.get(`${id} thumb_sm`)! },
        { key: patch.thumb_lg_key as string, bytes: made.get(`${id} thumb_lg`)! },
      );
      const live = made.get(`${id} live_video`);
      if (live !== undefined) {
        patch.live_video_key = `live/${sha256(live)}.mov`;
        files.push({ key: patch.live_video_key, bytes: live });
      }
      const raw = made.get(`${id} raw`);
      if (raw !== undefined) {
        patch.raw_key = `raw/${sha256(raw)}.dng`;
        patch.raw_bytes = raw.length;
        files.push({ key: patch.raw_key, bytes: raw });
      }
      patches.set(id, patch);
    }
  } finally {
    rmSync(directory, { recursive: true });
  }

  return {
    patches,
    upload: async (bucket) => {
      let added = 0;
      for (const { key, bytes } of files) {
        // 같은 키가 이미 있으면 덮어쓰지 않고 null을 준다(AGENTS.md 0-9).
        if ((await bucket.put(key, bytes, { onlyIf: { etagDoesNotMatch: "*" } })) !== null) added += 1;
      }
      return added;
    },
  };
}
