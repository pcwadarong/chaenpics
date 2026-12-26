/**
 * `make-sample`이 레포의 가짜 파일을 그대로 펼치고, 이미 있는 폴더는 덮지 않으며, 펼친 폴더의 계획이 연습에 쓸 모양인지 본다.
 * 계획은 실제 exiftool과 ffprobe로 만든다(라이브 짝의 표지를 읽는지까지).
 */
import { mkdir, mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { openExifReader } from "../src/exiftool.ts";
import { ffprobe } from "../src/ffprobe.ts";
import { describePlan } from "../src/metadata.ts";
import { hostPath } from "../src/paths.ts";
import { makePlan } from "../src/plan.ts";
import { makeSample, SAMPLE_LAYOUT } from "../src/sample.ts";
import { diskSource } from "../src/source.ts";

describe("make-sample", () => {
  let base: string;
  beforeAll(async () => {
    base = await mkdtemp(path.join(tmpdir(), "bulk-sample-"));
  });
  afterAll(async () => {
    await rm(base, { recursive: true, force: true });
  });

  it("없는 폴더를 주면 레포의 가짜 파일을 바이트 그대로 펼친다", async () => {
    const root = path.join(base, "연습 사진");
    expect(await makeSample(root)).toBe(0);
    for (const [segments, source] of SAMPLE_LAYOUT) {
      const copied = await readFile(path.join(root, ...segments));
      expect(copied.equals(await readFile(new URL(`../sample/${source}`, import.meta.url))), segments.join("/")).toBe(true);
    }
  });

  it("이미 있는 폴더를 주면 아무것도 쓰지 않고 2로 끝난다", async () => {
    const root = path.join(base, "이미 있음");
    await mkdir(root);
    const mine = path.join(root, "IMG_0001.jpg");
    await writeFile(mine, "내 파일");
    const before = await stat(mine);
    expect(await makeSample(root)).toBe(2);
    expect(await readFile(mine, "utf8")).toBe("내 파일");
    expect((await stat(mine)).mtimeMs).toBe(before.mtimeMs);
    await expect(stat(path.join(root, "여행"))).rejects.toThrow();
  });

  it("위 폴더가 없으면 만들지 않고 2로 끝난다", async () => {
    const parent = path.join(base, "OneDrive로 옮긴 바탕 화면");
    expect(await makeSample(path.join(parent, "연습 사진"))).toBe(2);
    await expect(stat(parent)).rejects.toThrow();
  });

  it("펼친 폴더의 계획은 9개 = 올림 5 + 라이브 영상 1 + 같은 사진 1 + 못 올림 1 + 사진 아님 1이고 라이브 짝을 묶는다", async () => {
    const root = path.join(base, "계획");
    expect(await makeSample(root)).toBe(0);
    const exif = openExifReader();
    try {
      const scanned = await makePlan(root, { path: hostPath, source: diskSource });
      const plan = await describePlan(scanned, { path: hostPath, source: diskSource, exif, probe: ffprobe() });
      const statuses = new Map<string, number>();
      for (const o of plan.outcomes) statuses.set(o.status, (statuses.get(o.status) ?? 0) + 1);
      expect(Object.fromEntries(statuses)).toEqual({ upload: 5, live_video: 1, duplicate: 1, rejected: 1, skipped: 1 });
      const heic = plan.outcomes.find((o) => o.path.endsWith("IMG_0103.HEIC"));
      const mov = plan.outcomes.find((o) => o.path.endsWith("IMG_0103.MOV"));
      expect(heic?.status === "upload" && heic.meta?.fields.live_video?.sha256).toBe(mov?.status === "live_video" && mov.sha256);
      expect(plan.folders.map((f) => f.names.join(" / "))).toEqual(["간직", "블로그 대기", "여행", "여행 / 2024.10 제주"]);
    } finally {
      await exif.close();
    }
  }, 60_000);
});
