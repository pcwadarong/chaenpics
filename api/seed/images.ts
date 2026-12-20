import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { SeedableBucket } from "../src/env.ts";
import { library } from "./library.ts";

type MockPhoto = {
  r2_key: string;
  thumb_sm_key: string;
  thumb_lg_key: string;
  mime: string;
  width: number;
  height: number;
  duration_ms: number | null;
};

/** iOS의 `MockPhotoRepository.palette`와 같은 순서라서, 같은 사진은 앱의 목데이터와 같은 색이다. */
const PALETTE = [
  0x5db8bc, 0xe8d9c4, 0xa7c4b5, 0xd8b48c, 0x6e9fa3, 0xe9d9a8, 0xc9e7e8, 0xc8a58a, 0xb9c7a4, 0xf0d2b4, 0x8fb7ba,
];

/** 썸네일의 긴 변(docs/PLAN.md 업로드 흐름). */
const THUMB_SM_EDGE = 512;
const THUMB_LG_EDGE = 1600;

/** 목데이터 사진마다 원본과 썸네일 두 장. 크기, 비율, 형식, 동영상 길이는 목데이터의 값이다. */
function mockFiles() {
  return (library.photos as MockPhoto[]).flatMap((photo, index) => {
    const color = PALETTE[index % PALETTE.length]!;
    const thumb = (key: string, edge: number) => {
      const scale = edge / Math.max(photo.width, photo.height);
      const size = { width: Math.round(photo.width * scale), height: Math.round(photo.height * scale) };
      return { key, mime: "image/jpeg", ...size, color, durationMs: null };
    };
    const { r2_key: key, mime, width, height, duration_ms: durationMs } = photo;
    return [
      { key, mime, width, height, color, durationMs },
      thumb(photo.thumb_sm_key, THUMB_SM_EDGE),
      thumb(photo.thumb_lg_key, THUMB_LG_EDGE),
    ];
  });
}

/** 아직 없는 파일만 만들어 넣고, 넣은 수를 준다. */
export async function seedImages(bucket: SeedableBucket): Promise<number> {
  const existing = new Set<string>();
  let cursor: string | undefined;
  do {
    const listed = await bucket.list({ cursor });
    for (const { key } of listed.objects) existing.add(key);
    cursor = listed.truncated ? listed.cursor : undefined;
  } while (cursor !== undefined);

  const missing = mockFiles().filter(({ key }) => !existing.has(key));
  if (missing.length === 0) return 0;

  const directory = mkdtempSync(join(tmpdir(), "chaenpics-seed-"));
  try {
    const files = missing.map((file, index) => ({ ...file, path: join(directory, `${index}.${file.key.split(".").at(-1)}`) }));
    const { status, error } = spawnSync("swift", [join(import.meta.dirname, "images.swift")], {
      input: JSON.stringify(files),
      stdio: ["pipe", "inherit", "inherit"],
    });
    if (status !== 0) {
      throw new Error("목데이터 이미지를 만들지 못했다. macOS와 Xcode의 swift 명령이 필요하다.", { cause: error });
    }
    for (const { key, path } of files) {
      // 위에서 본 뒤에 생긴 파일도 덮어쓰지 않는다(AGENTS.md 0-9).
      await bucket.put(key, readFileSync(path), { onlyIf: { etagDoesNotMatch: "*" } });
    }
    return files.length;
  } finally {
    rmSync(directory, { recursive: true });
  }
}
