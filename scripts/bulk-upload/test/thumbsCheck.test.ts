/**
 * `thumbs-check` 명령: 몇 장을 고르는 규칙, HTML, 보고서 폴더에만 쓰는지. 썸네일 자체는 `thumbs.test.ts`가 본다.
 */
import { readdirSync, readFileSync } from "node:fs";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { pickSample, sampleSource, type CheckedFile, type ThumbsCheck, thumbsCheckHtml, writeThumbsCheck } from "../src/thumbsCheck.ts";
import type { Source } from "../src/source.ts";
import { fakeSource, jpeg, ROOT } from "./fakeSource.ts";

const p = path.win32;
const at = (relative: string) => p.join(ROOT, relative);

describe("몇 장 고르기", () => {
  const source = fakeSource({
    ...Object.fromEntries(Array.from({ length: 10 }, (_, i) => [`여행\\IMG_${i}.JPG`, jpeg(`j${i}`)])),
    "여행\\IMG_3.MOV": jpeg("live"),
    "여행\\IMG_3.txt": jpeg("note"),
    "필름\\scan.tif": jpeg("tif"),
    "RAW\\DSC_1.NEF": jpeg("nef"),
    "RAW\\DSC_1.JPG": jpeg("nefjpg"),
    "$RECYCLE.BIN\\old.jpg": jpeg("bin"),
    ".숨김\\a.jpg": jpeg("hidden"),
  });

  it("형식마다 돌아가며 고르고, 같은 형식 안에서는 고르게 띄운다", async () => {
    const picked = await pickSample(p, source, ROOT, 5);
    // jpg 3장, mov, nef, tif가 한 장씩 먼저 들어가고, 남은 한 장은 jpg로.
    expect(picked.filter((f) => f.endsWith(".TIF") || f.endsWith(".tif"))).toEqual([at("필름\\scan.tif")]);
    expect(picked).toContain(at("RAW\\DSC_1.NEF"));
    expect(picked).toContain(at("여행\\IMG_3.MOV"));
    expect(picked.some((f) => f.includes("$RECYCLE.BIN") || f.includes(".숨김"))).toBe(false);
    expect(picked.some((f) => f.endsWith(".txt"))).toBe(false);
  });

  it("고른 파일과 같은 이름의 짝(라이브 영상, RAW 짝)을 같이 넣는다", async () => {
    const picked = await pickSample(p, source, ROOT, 4);
    expect(picked).toContain(at("여행\\IMG_3.MOV"));
    expect(picked).toContain(at("여행\\IMG_3.JPG"));
    expect(picked).toContain(at("RAW\\DSC_1.NEF"));
    expect(picked).toContain(at("RAW\\DSC_1.JPG"));
  });

  it("몇 번을 돌려도 같은 파일을 고른다", async () => {
    expect(await pickSample(p, source, ROOT, 6)).toEqual(await pickSample(p, source, ROOT, 6));
  });

  it("고른 파일과 그 위 폴더만 보이게 한다", async () => {
    const picked = [at("여행\\IMG_3.JPG"), at("여행\\IMG_3.MOV")];
    const narrowed = sampleSource(p, source, ROOT, picked);
    expect((await narrowed.list(ROOT)).map((e) => e.name)).toEqual(["여행"]);
    expect((await narrowed.list(at("여행"))).map((e) => e.name).sort()).toEqual(["IMG_3.JPG", "IMG_3.MOV"]);
  });
});

const photo = (name: string, result: CheckedFile["result"]): CheckedFile => ({
  outcome: {
    status: "upload",
    path: `/사진/${name}`,
    segments: [name],
    folder: [],
    size: 1,
    mtimeMs: 1,
    sha256: result.sha256,
    md5: "m",
    format: { format: "jpeg", mime: "image/jpeg", extension: "jpg", kind: "photo" },
    meta: { fields: { kind: "photo", width: 4, height: 3 } },
  } as unknown as CheckedFile["outcome"],
  result,
});
const made = (sha256: string): CheckedFile["result"] => ({
  ok: true,
  sha256,
  lg: Buffer.from(`lg-${sha256}`),
  sm: Buffer.from(`sm-${sha256}`),
  lgSize: { width: 4, height: 3 },
  smSize: { width: 4, height: 3 },
  uniform: false,
});

describe("HTML", () => {
  it("파일 이름, 경로, 이유를 이스케이프한다", () => {
    const check: ThumbsCheck = {
      root: "/사진",
      files: [photo(`<img src=x onerror="a">.jpg`, made("a")), photo("<b>.jpg", { ok: false, sha256: "b", reason: "<script>" })],
      skipped: [{ path: "/사진/<i>.png", reason: "a & b" }],
    };
    const html = thumbsCheckHtml(check, (i, s) => `${i}-${s}.jpg`);
    expect(html).not.toMatch(/<img src=x|<b>|<script>|<i>/);
    expect(html).toContain("&lt;img src=x onerror=&quot;a&quot;&gt;.jpg");
    expect(html).toContain("못 만듦: &lt;script&gt;");
    expect(html).toContain("a &amp; b");
    // 못 만든 파일에는 그림 자리를 만들지 않는다(회색 그림으로 채우지 않는다).
    expect(html).toContain('src="0-lg.jpg"');
    expect(html).not.toContain('src="1-lg.jpg"');
  });
});

describe("보고서 폴더에만 쓴다", () => {
  let dir: string;
  beforeAll(async () => {
    dir = await mkdtemp(path.join(tmpdir(), "thumbs-check-"));
  });
  afterAll(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("사진 폴더 안이면 아무것도 쓰지 않고 멈춘다", async () => {
    const root = path.join(dir, "사진");
    await mkdir(root);
    await writeFile(path.join(root, "a.jpg"), "a");
    const check: ThumbsCheck = { root, files: [photo("a.jpg", made("a"))], skipped: [] };
    await expect(writeThumbsCheck(path, check, path.join(root, "보고서"), "s")).rejects.toThrow("사진 폴더 안");
    expect(readdirSync(root)).toEqual(["a.jpg"]);
  });

  it("밖이면 HTML과 만든 썸네일만 쓰고, 같은 이름이 있으면 덮지 않는다", async () => {
    const root = path.join(dir, "사진");
    const reportDir = path.join(dir, "보고서");
    const check: ThumbsCheck = {
      root,
      files: [photo("a.jpg", made("a")), photo("b.jpg", { ok: false, sha256: "b", reason: "깨짐" })],
      skipped: [],
    };
    const html = await writeThumbsCheck(path, check, reportDir, "20261226-120000");
    expect(path.dirname(html)).toBe(path.join(reportDir, "썸네일-확인-20261226-120000"));
    expect(readdirSync(path.dirname(html)).sort()).toEqual(["001-lg.jpg", "001-sm.jpg", "썸네일-확인.html"]);
    expect(readFileSync(path.join(path.dirname(html), "001-lg.jpg"), "utf8")).toBe("lg-a");
    expect(readdirSync(root)).toEqual(["a.jpg"]);
    await expect(writeThumbsCheck(path, check, reportDir, "20261226-120000")).rejects.toThrow(/EEXIST/);
  });
});

describe("큰 폴더", () => {
  it("한 형식이 8만 장인 폴더에서도 금방 고른다", async () => {
    // 진짜 파일 대신 이름만 주는 원본. 고르기는 목록만 보고 파일을 열지 않는다.
    // 파일마다 목록을 새로 복사하면 장 수의 제곱으로 느려져 8만 장에 10초쯤 걸린다(이 맥에서 4만 장 2.7초). 지금은 0.3초 안팎이다.
    const big: Source = {
      ...fakeSource({}),
      async list(dir) {
        if (dir === ROOT) return Array.from({ length: 2 }, (_, i) => ({ name: `폴더${i}`, type: "dir" as const }));
        return Array.from({ length: 40_000 }, (_, i) => ({ name: `IMG_${String(i).padStart(5, "0")}.JPG`, type: "file" as const }));
      },
    };
    const started = performance.now();
    const picked = await pickSample(p, big, ROOT, 24);
    expect(performance.now() - started).toBeLessThan(2000);
    expect(picked).toHaveLength(24);
    // 두 폴더에 고르게 퍼진다.
    expect(new Set(picked.map((f) => p.dirname(f))).size).toBe(2);
  });
});
