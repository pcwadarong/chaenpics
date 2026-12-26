/**
 * 썸네일 두 장을 실제 도구(sharp, heic-decode, exiftool, ffmpeg)로 만들어 본다. 가짜 그림만 쓰고, 이 맥을 오래 쓰지 않게
 * 동시에 두 장까지만 만든다. 방향은 네 칸 색판의 귀퉁이 색으로 읽는다(`fakeMedia.ts`).
 */
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import sharp from "sharp";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { type ExifReader, openExifReader } from "../src/exiftool.ts";
import { frameArgs, needsToneMap } from "../src/ffmpeg.ts";
import type { Plan } from "../src/plan.ts";
import { keepsProfile, orient } from "../src/thumbRender.ts";
import { heicColor, openThumbnailer, sameShape, type ThumbJob, thumbJobs, type Thumbnailer, type ThumbResult, thumbSizes } from "../src/thumbs.ts";
import { centerPixel, corners, fakeCr2, ffmpegMake, jobFor, profileName, QUAD, quad, quadJpeg, size, storedPixel, withIrot, withPrimaries } from "./fakeMedia.ts";

const fixture = (name: string) => readFileSync(new URL(`./fixtures/${name}`, import.meta.url));

describe("크기와 모양", () => {
  it("앱, 웹과 같은 반올림으로 두 장의 크기를 정한다", () => {
    expect(thumbSizes(4032, 3024)).toEqual({ sm: { width: 512, height: 384 }, lg: { width: 1600, height: 1200 } });
    // 앱 `Thumbnails.make`의 주석: ImageIO는 1600 × 1199로 줄이지만 원본 크기로 정하면 1600 × 1200이다.
    expect(thumbSizes(4000, 2999).lg).toEqual({ width: 1600, height: 1200 });
    expect(thumbSizes(400, 300)).toEqual({ sm: { width: 400, height: 300 }, lg: { width: 400, height: 300 } });
  });

  it("가로세로가 바뀌었으면 다른 모양이다", () => {
    expect(sameShape({ width: 1600, height: 1200 }, { width: 4032, height: 3024 })).toBe(true);
    expect(sameShape({ width: 1200, height: 1600 }, { width: 4032, height: 3024 })).toBe(false);
    expect(sameShape({ width: 1600, height: 900 }, { width: 4032, height: 3024 })).toBe(false);
    // 아주 긴 파노라마는 1px 반올림이 1%보다 크다.
    expect(sameShape({ width: 1600, height: 1 }, { width: 100000, height: 10 })).toBe(true);
    expect(sameShape({ width: 1616, height: 1080 }, { width: 6000, height: 4000 })).toBe(true);
  });

  it("HEIC의 색 공간은 ICC 프로필, 없으면 nclx 번호로 정하고 모르는 것은 거절한다", () => {
    const icc = Buffer.from("icc");
    expect(heicColor({ iccProfile: icc, colorPrimaries: 9 })).toBe(icc);
    expect(heicColor({})).toBe(null);
    expect(heicColor({ colorPrimaries: 1 })).toBe(null);
    expect(heicColor({ colorPrimaries: 5 })).toBe(null);
    expect(heicColor({ colorPrimaries: 6 })).toBe(null);
    expect(heicColor({ colorPrimaries: 12 })).toBe("p3");
    expect(heicColor({ colorPrimaries: 9 })).toEqual({ problem: expect.stringContaining("9") });
  });

  it("EXIF 방향 1~8을 직접 적용한 것이 sharp의 autoOrient와 같다", async () => {
    for (let n = 1; n <= 8; n++) {
      const jpeg = await quadJpeg(n);
      const raw = await sharp(jpeg).raw().toBuffer({ resolveWithObject: true });
      const manual = orient(sharp(raw.data, { raw: raw.info }), n);
      expect(await corners(manual.clone()), `방향 ${n}`).toBe(await corners(sharp(jpeg).autoOrient()));
    }
  });

  it("RAW 짝의 RAW는 짝 사진으로 썸네일을 만든다", () => {
    const format = { format: "jpeg", mime: "image/jpeg", extension: "jpg", kind: "photo" } as const;
    const rawFormat = { format: "raw", mime: "image/x-canon-cr2", extension: "cr2", kind: "photo" } as const;
    const base = { segments: [], folder: [], size: 10, mtimeMs: 1, md5: "m" };
    const meta = (width: number, height: number, bundle?: { id: string; partnerPath: string; role: "raw" | "picture" }) =>
      ({ fields: { width, height }, takenAtSource: "exif", tzSource: "file", locationSource: null, ...(bundle === undefined ? {} : { bundle }) }) as never;
    const plan = {
      root: "/r",
      inboxSources: [],
      folders: [],
      outcomes: [
        { status: "upload", path: "/r/A.JPG", format, sha256: "jpg", ...base, meta: meta(30, 40, { id: "b", partnerPath: "/r/A.CR2", role: "picture" }) },
        { status: "upload", path: "/r/A.CR2", format: rawFormat, sha256: "raw", ...base, meta: meta(30, 40, { id: "b", partnerPath: "/r/A.JPG", role: "raw" }) },
        { status: "live_video", path: "/r/B.MOV", photoPath: "/r/B.HEIC", format, sha256: "mov", ...base },
      ],
    } as unknown as Plan;
    expect(thumbJobs(plan).map((job) => [job.sha256, job.source.path, job.source.sha256, job.width, job.height])).toEqual([
      ["jpg", "/r/A.JPG", "jpg", 30, 40],
      ["raw", "/r/A.JPG", "jpg", 30, 40],
    ]);
  });
});

describe("ffmpeg 인자", () => {
  it("파일 이름은 file: 뒤의 절대 경로 하나로만 들어가고, 출력은 파이프다", () => {
    for (const name of ["-y.mov", "http:x.mov", "concat:a.mov|b.mov", "사진 1.mov"]) {
      const args = frameArgs(path.join("/videos", name), { transfer: null, primaries: null }, "darwin");
      const input = args[args.indexOf("-i") + 1];
      expect(input).toBe(`file:${path.resolve("/videos", name)}`);
      expect(args.filter((arg) => arg.includes(name))).toEqual([input]);
      expect(args.slice(args.indexOf("-protocol_whitelist"), args.indexOf("-protocol_whitelist") + 2)).toEqual(["-protocol_whitelist", "file"]);
      expect(args.indexOf("-protocol_whitelist")).toBeLessThan(args.indexOf("-i"));
      expect(args.at(-1)).toBe("pipe:1");
      expect(args).not.toContain("-y");
    }
    expect(frameArgs("C:\\사진\\a.mov", { transfer: null, primaries: null }, "win32")).toContain("file:C:\\사진\\a.mov");
  });

  it("HDR(PQ, HLG)과 BT.2020만 톤을 눌러 SDR로 바꾼다", () => {
    expect(needsToneMap({ transfer: "arib-std-b67", primaries: "bt2020" })).toBe(true);
    expect(needsToneMap({ transfer: "smpte2084", primaries: "bt2020" })).toBe(true);
    expect(needsToneMap({ transfer: "bt709", primaries: "bt709" })).toBe(false);
    expect(frameArgs("/a.mov", { transfer: "arib-std-b67", primaries: "bt2020" }).join(" ")).toContain("tonemap");
    expect(frameArgs("/a.mov", { transfer: "bt709", primaries: "bt709" }).join(" ")).not.toContain("tonemap");
  });
});

describe("실제 도구로 만든다", () => {
  let dir: string;
  let exif: ExifReader;
  let thumbs: Thumbnailer;
  const make = (job: ThumbJob) => thumbs.make(job);
  const write = async (name: string, bytes: Buffer | Promise<Buffer>) => {
    const file = path.join(dir, name);
    await writeFile(file, await bytes);
    return file;
  };
  const ok = async (job: ThumbJob) => {
    const result = await make(job);
    if (!result.ok) throw new Error(result.reason);
    return result;
  };

  beforeAll(async () => {
    dir = await mkdtemp(path.join(tmpdir(), "bulk-thumbs-"));
    exif = openExifReader();
    thumbs = openThumbnailer({ exif, concurrency: 2 });
  });

  afterAll(async () => {
    await thumbs.close();
    await exif.close();
    // 스레드와 ffmpeg가 남지 않는다.
    expect(thumbs.threadIds()).toEqual([]);
    expect(thumbs.pids()).toEqual([]);
    await rm(dir, { recursive: true, force: true });
  });

  it("JPEG 방향 1~8: 한 번만 돌리고 사진 정보의 크기로 줄인다", async () => {
    for (let n = 1; n <= 8; n++) {
      const file = await write(`orient-${n}.jpg`, quadJpeg(n));
      const sideways = n >= 5;
      const result = await ok(await jobFor(file, sideways ? QUAD.height : QUAD.width, sideways ? QUAD.width : QUAD.height));
      expect(await size(result.lg), `방향 ${n}`).toEqual(sideways ? { width: 32, height: 64 } : { width: 64, height: 32 });
      expect(await corners(result.lg), `방향 ${n}`).toBe(await corners(sharp(await quadJpeg(n)).autoOrient()));
      // 6은 시계 방향 90도: 왼쪽 아래 파랑이 왼쪽 위로 온다.
      if (n === 6) expect(await corners(result.lg)).toBe("bryg");
    }
  });

  it("사진 정보와 방향이 다르면 만들지 않는다", async () => {
    const file = await write("turned.jpg", quadJpeg(6));
    const result = await make(await jobFor(file, QUAD.width, QUAD.height));
    expect(result).toEqual({ ok: false, sha256: "a".repeat(64), reason: expect.stringContaining("썸네일 방향이나 크기가 달라요") });
  });

  it("큰 사진은 1600px, 512px로 줄이고 키우지 않는다", async () => {
    const big = await write("big.jpg", quad(4000, 2999).jpeg().toBuffer());
    const result = await ok(await jobFor(big, 4000, 2999));
    expect(await size(result.lg)).toEqual({ width: 1600, height: 1200 });
    expect(await size(result.sm)).toEqual({ width: 512, height: 384 });
    expect(await corners(result.sm)).toBe("rgby");
    const small = await write("small.png", quad(300, 200).png().toBuffer());
    const tiny = await ok(await jobFor(small, 300, 200));
    expect([await size(tiny.lg), await size(tiny.sm)]).toEqual([{ width: 300, height: 200 }, { width: 300, height: 200 }]);
    // 두 장 모두 JPEG이고 품질은 앱과 같은 85에 가깝다.
    expect((await sharp(result.lg).metadata()).format).toBe("jpeg");
  }, 30_000);

  it("HEIC: libheif가 돌린 그대로 쓰고 EXIF 방향을 더 적용하지 않는다", async () => {
    // irot은 반시계 방향이다. 1이면 오른쪽 위 초록이 왼쪽 위로 온다.
    const turns = { 0: "rgby", 1: "gyrb", 2: "ybgr", 3: "bryg" } as const;
    for (const [turn, want] of Object.entries(turns)) {
      const t = Number(turn) as 0 | 1 | 2 | 3;
      const file = await write(`irot-${t}.heic`, Promise.resolve(withIrot(fixture("quad.heic"), t)));
      const sideways = t % 2 === 1;
      const result = await ok(await jobFor(file, sideways ? 32 : 64, sideways ? 64 : 32));
      expect(await size(result.lg), `irot ${t}`).toEqual(sideways ? { width: 32, height: 64 } : { width: 64, height: 32 });
      expect(await corners(result.lg), `irot ${t}`).toBe(want);
    }
  });

  it("Display P3 HEIC는 P3 프로필을 붙여 값을 지킨다. ICC 프로필과 nclx 둘 다", async () => {
    // fixtures/p3.heic는 sRGB (60, 170, 90) 색을 Display P3 값 (93, 168, 99)로 적고 P3 ICC 프로필을 붙인 판이다.
    // 앱처럼 P3 값을 그대로 두고 프로필을 붙인다. 프로필대로 읽으면 (60, 170, 90)이고, 프로필을 잃으면 (93, 168, 99)로 바래 보인다.
    // HEVC 압축 오차를 조금 둔다.
    const near = (pixel: number[], want: number[]) => pixel.every((v, i) => Math.abs(v - want[i]!) < 8);
    const viaIcc = await ok(await jobFor(await write("p3.heic", Promise.resolve(fixture("p3.heic"))), 64, 32));
    for (const image of [viaIcc.lg, viaIcc.sm]) {
      expect(await profileName(image)).toMatch(/P3/);
      expect(near(await centerPixel(image), [60, 170, 90]), `${await centerPixel(image)}`).toBe(true);
      expect(near(await storedPixel(image), [93, 168, 99]), `${await storedPixel(image)}`).toBe(true);
    }

    // nclx로만 P3라고 적힌 HEIC에도 P3 프로필을 붙인다. 값은 파일 그대로라 sRGB라고 적힌 같은 화소와 값이 같고 프로필만 다르다.
    const plain = await ok(await jobFor(await write("nclx-srgb.heic", Promise.resolve(fixture("quad.heic"))), 64, 32));
    const p3 = await ok(await jobFor(await write("nclx-p3.heic", Promise.resolve(withPrimaries(fixture("quad.heic"), 12))), 64, 32));
    expect(await profileName(plain.lg)).toBe(null);
    expect(await profileName(p3.lg)).toMatch(/P3/);
    expect(await corners(p3.lg)).toBe("rgby");
    expect(await storedPixel(p3.lg)).toEqual(await storedPixel(plain.lg));
    const bt2020 = await make(await jobFor(await write("nclx-2020.heic", Promise.resolve(withPrimaries(fixture("quad.heic"), 9))), 64, 32));
    expect(bt2020).toMatchObject({ ok: false, reason: expect.stringContaining("색 영역") });
  });

  it("P3 JPEG, P3 16비트 PNG는 P3 프로필을 지키고 흑백, CMYK, 프로필 없는 것은 sRGB로 바꾼다. 바래거나 까맣지 않다", async () => {
    const red = { width: 40, height: 20, channels: 3 as const, background: { r: 200, g: 30, b: 30 } };
    const nearRed = (p: number[]) => expect(p.map((v, i) => Math.abs(v - [200, 30, 30][i]!) < 8)).toEqual([true, true, true]);
    const cases: [string, Promise<Buffer>, string | null, (pixel: number[]) => void][] = [
      ["clear.png", sharp({ create: { width: 40, height: 20, channels: 4, background: { r: 0, g: 0, b: 0, alpha: 0 } } }).png().toBuffer(), null, (p) => expect(p).toEqual([255, 255, 255])],
      ["half.png", sharp({ create: { width: 40, height: 20, channels: 4, background: { r: 0, g: 0, b: 0, alpha: 0.5 } } }).png().toBuffer(), null, (p) => p.forEach((v) => expect(Math.abs(v - 128)).toBeLessThan(6))],
      ["deep.png", sharp({ create: red }).toColourspace("rgb16").png().toBuffer(), null, nearRed],
      ["gray.png", sharp({ create: red }).toColourspace("b-w").png().toBuffer(), null, (p) => expect(new Set(p).size).toBe(1)],
      ["cmyk.jpg", sharp({ create: red }).toColourspace("cmyk").jpeg().toBuffer(), null, (p) => expect(p[0]! > 150 && p[1]! < 80 && p[2]! < 80).toBe(true)],
      ["p3.jpg", sharp({ create: red }).withIccProfile("p3", { attach: true }).jpeg().toBuffer(), "P3", nearRed],
      ["p3-deep.png", sharp({ create: red }).withIccProfile("p3", { attach: true }).toColourspace("rgb16").png().toBuffer(), "P3", nearRed],
    ];
    for (const [name, bytes, profile, check] of cases) {
      const result = await ok(await jobFor(await write(name, bytes), 40, 20));
      const meta = await sharp(result.lg).metadata();
      expect([name, meta.space, meta.channels, meta.depth]).toEqual([name, "srgb", 3, "uchar"]);
      const kept = await profileName(result.lg);
      if (profile === null) expect(kept, name).toBe(null);
      else expect(kept, name).toContain(profile);
      // 프로필대로 sRGB로 읽은 색이 원본과 가깝다.
      check(await centerPixel(result.lg));
    }
    // P3 값 자체는 옮기지 않았다(sRGB 빨강 (200, 30, 30)의 P3 값은 대략 (184, 50, 41)).
    const p3 = await ok(await jobFor(await write("p3-again.jpg", cases[5]![1]), 40, 20));
    expect((await storedPixel(p3.lg)).map((v, i) => Math.abs(v - [184, 50, 41][i]!) < 6)).toEqual([true, true, true]);
  });

  it("지킬 프로필: RGB이고 HDR(PQ, HLG)이 아닐 때만", () => {
    const icc = (space: string, cicpTransfer?: number) => {
      const tags = cicpTransfer === undefined ? 0 : 1;
      const bytes = Buffer.alloc(132 + tags * 12 + 12);
      bytes.write(space, 16, "latin1");
      bytes.writeUInt32BE(tags, 128);
      if (tags) {
        bytes.write("cicp", 132, "latin1");
        bytes.writeUInt32BE(144, 136);
        bytes.writeUInt32BE(12, 140);
        bytes.write("cicp", 144, "latin1");
        bytes[144 + 8] = 9;
        bytes[144 + 9] = cicpTransfer!;
      }
      return bytes;
    };
    expect(keepsProfile({ icc: icc("RGB "), channels: 3 })).toBe(true);
    expect(keepsProfile({ icc: icc("RGB ", 1), channels: 4 })).toBe(true);
    expect(keepsProfile({ icc: icc("RGB ", 16), channels: 3 })).toBe(false);
    expect(keepsProfile({ icc: icc("RGB ", 18), channels: 3 })).toBe(false);
    expect(keepsProfile({ icc: icc("GRAY"), channels: 1 })).toBe(false);
    expect(keepsProfile({ icc: icc("CMYK"), channels: 4 })).toBe(false);
    expect(keepsProfile({ channels: 3 })).toBe(false);
  });

  it("RAW: 내장 JPEG와 RAW의 방향 가운데 있는 것을 한 번, 둘이 다르면 만들지 않는다", async () => {
    const preview = (orientation?: number) => (orientation === undefined ? quad().jpeg() : quad().withMetadata({ orientation }).jpeg()).toBuffer();
    // 내장 JPEG에 방향이 없고 RAW가 6(시계 90도)
    const plain = await write("A.CR2", Promise.resolve(fakeCr2(await preview(), 6)));
    const a = await ok(await jobFor(plain, 32, 64));
    expect(await corners(a.lg)).toBe("bryg");
    // 내장 JPEG만 3(180도)
    const own = await write("B.CR2", Promise.resolve(fakeCr2(await preview(3), null)));
    expect(await corners((await ok(await jobFor(own, 64, 32))).lg)).toBe("ybgr");
    // 둘 다 3이면 한 번만 돌린다. 두 번 돌리면 제자리가 된다.
    const same = await write("B3.CR2", Promise.resolve(fakeCr2(await preview(3), 3)));
    expect(await corners((await ok(await jobFor(same, 64, 32))).lg)).toBe("ybgr");
    // 내장 JPEG 3, RAW 1: 가로세로가 같아 모양 검사로는 못 잡으니 여기서 막는다.
    const differ = await write("B1.CR2", Promise.resolve(fakeCr2(await preview(3), 1)));
    expect(await make(await jobFor(differ, 64, 32))).toMatchObject({ ok: false, reason: expect.stringContaining("방향(1)과 안에 든 미리보기의 방향(3)이 달라") });
    // 방향이 하나도 없으면 그대로
    const none = await write("C.CR2", Promise.resolve(fakeCr2(await preview(), null)));
    expect(await corners((await ok(await jobFor(none, 64, 32))).lg)).toBe("rgby");
    // 미리보기가 큰 썸네일보다 작으면 흐린 썸네일이 남으니 만들지 않는다.
    expect(await make(await jobFor(none, 6400, 3200))).toMatchObject({ ok: false, reason: expect.stringContaining("미리보기가 작아요") });
    // 미리보기가 없는 RAW
    const empty = await write("D.CR2", Promise.resolve(Buffer.from([0x49, 0x49, 0x2a, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0])));
    expect(await make(await jobFor(empty, 64, 32))).toMatchObject({ ok: false });
  });

  describe("영상", () => {
    let source: string;
    beforeAll(async () => {
      source = await write("quad.png", quad().png().toBuffer());
      ffmpegMake(["-loop", "1", "-i", source, "-t", "0.2", "-r", "10", "-c:v", "libx264", "-pix_fmt", "yuv420p", path.join(dir, "quad.mp4")]);
    });

    it("화면 회전 90, 180, 270을 ffmpeg가 한 번만 적용한다", async () => {
      // `-display_rotation`은 반시계 방향이다.
      const want = { 0: "rgby", 90: "gyrb", 180: "ybgr", 270: "bryg" } as const;
      for (const [degrees, corner] of Object.entries(want)) {
        const file = path.join(dir, `rot-${degrees}.mov`);
        ffmpegMake(["-display_rotation", degrees, "-i", path.join(dir, "quad.mp4"), "-c", "copy", file]);
        const sideways = degrees === "90" || degrees === "270";
        const result = await ok(await jobFor(file, sideways ? 32 : 64, sideways ? 64 : 32));
        expect(await corners(result.lg), `${degrees}도`).toBe(corner);
        expect(result.uniform).toBe(false);
      }
    });

    it("까만 첫 장은 올리되 한 가지 색으로 표시한다", async () => {
      const file = path.join(dir, "black.mp4");
      ffmpegMake(["-f", "lavfi", "-i", "color=c=black:s=64x32:d=0.2", "-c:v", "libx264", "-pix_fmt", "yuv420p", file]);
      const result = await ok(await jobFor(file, 64, 32));
      expect(result.uniform).toBe(true);
      expect(Math.max(...(await centerPixel(result.lg)))).toBeLessThan(20);
    });

    it("HDR(HLG) 영상의 첫 장이 바래거나 까맣지 않다", async () => {
      const file = path.join(dir, "hlg.mov");
      // 중간 밝기 회색을 HLG로 적어 둔 10비트 HEVC. 톤을 누르지 않으면 바래거나 어둡게 나온다.
      ffmpegMake([
        "-f", "lavfi", "-i", "color=c=0x808080:s=64x32:d=0.2", "-c:v", "libx265", "-x265-params", "log-level=none",
        "-pix_fmt", "yuv420p10le", "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc", "-tag:v", "hvc1", file,
      ]);
      const result = await ok(await jobFor(file, 64, 32));
      const [r, g, b] = await centerPixel(result.lg);
      expect(Math.max(r, g, b) - Math.min(r, g, b)).toBeLessThan(12);
      expect(r).toBeGreaterThan(60);
      expect(r).toBeLessThan(220);
    }, 30_000);
  });

  it("깨진 파일, 잘린 파일, 바뀐 파일은 만들지 않는다", async () => {
    const whole = await quadJpeg(1, 400, 300);
    const cut = await write("cut.jpg", Promise.resolve(whole.subarray(0, Math.floor(whole.length / 2))));
    expect(await make(await jobFor(cut, 400, 300))).toMatchObject({ ok: false });
    const junk = await write("junk.jpg", Promise.resolve(Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(500, 7)])));
    expect(await make(await jobFor(junk, 400, 300))).toMatchObject({ ok: false, reason: expect.stringContaining("풀지 못했어요") });
    const heic = await write("junk.heic", Promise.resolve(Buffer.concat([fixture("quad.heic").subarray(0, 40), Buffer.alloc(200, 1)])));
    expect(await make(await jobFor(heic, 64, 32))).toMatchObject({ ok: false });
    const mov = await write("junk.mov", Promise.resolve(Buffer.concat([Buffer.from([0, 0, 0, 0x14, 0x66, 0x74, 0x79, 0x70, 0x71, 0x74, 0x20, 0x20]), Buffer.alloc(300, 3)])));
    expect(await make(await jobFor(mov, 64, 32))).toMatchObject({ ok: false });

    // 계획을 만든 뒤 내용만 바뀐 파일(크기와 고친 시각은 계획과 같다고 친다): 해시가 달라 다른 사진의 썸네일이 되지 않는다.
    const file = await write("changed.jpg", quadJpeg(1));
    const job = await jobFor(file, 64, 32);
    const other = Buffer.from(await quadJpeg(1));
    other[other.length - 3] = other[other.length - 3]! ^ 1;
    await writeFile(file, other);
    const now = await jobFor(file, 64, 32);
    expect(now.source.size).toBe(job.source.size);
    const changed = await make({ ...job, source: { ...job.source, mtimeMs: now.source.mtimeMs } });
    expect(changed).toMatchObject({ ok: false, reason: "계획을 만든 뒤 파일 내용이 바뀌었어요" });
    // 고친 시각이 바뀐 파일
    expect(await make(job)).toMatchObject({ ok: false, reason: expect.stringContaining("바뀌었거나") });
    // 없는 파일
    expect(await make({ ...job, source: { ...job.source, path: path.join(dir, "없음.jpg") } })).toMatchObject({ ok: false });
  });

  it("이름이 -나 프로토콜처럼 생긴 영상도 그 파일로 읽는다", async () => {
    const file = path.join(dir, "-y concat:a.mov");
    ffmpegMake(["-i", path.join(dir, "quad.mp4"), "-c", "copy", "-f", "mov", file]);
    expect(await corners((await ok(await jobFor(file, 64, 32))).lg)).toBe("rgby");
  });
});

describe("스레드가 멈추거나 죽어도 그 파일만 실패하고, 답이 다른 파일에 붙지 않는다", () => {
  let dir: string;
  beforeAll(async () => {
    dir = await mkdtemp(path.join(tmpdir(), "bulk-pool-"));
  });
  afterAll(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  /** 색 하나로 칠한 PNG. 이름마다 색이 달라 결과가 어느 파일의 것인지 색으로 안다. */
  const colored = async (name: string, index: number) => {
    const color = { r: (index * 53) % 256, g: (index * 101) % 256, b: (index * 157) % 256 };
    const file = path.join(dir, name);
    await writeFile(file, await sharp({ create: { width: 20 + (index % 7) * 30, height: 20, channels: 3, background: color } }).png().toBuffer());
    return { file, color, width: 20 + (index % 7) * 30 };
  };

  it("멈춤, 죽음, 오류, 다른 번호의 답이 섞여도 나머지는 자기 색의 썸네일을 받는다", async () => {
    const exif = openExifReader();
    const thumbs = openThumbnailer({
      exif,
      concurrency: 2,
      timeoutMs: 1500,
      tasksPerWorker: 3,
      maxTimeouts: 100,
      workerUrl: new URL("./fixtures/fake-worker.ts", import.meta.url),
    });
    try {
      const names = Array.from({ length: 24 }, (_, i) => (["stall", "crash", "throw", "wrong"][i % 6] ?? "ok") + `-${i}.png`);
      const files = await Promise.all(names.map((name, i) => colored(name, i)));
      const jobs = await Promise.all(files.map((f, i) => jobFor(f.file, f.width, 20, createHash("sha256").update(String(i)).digest("hex"))));
      const results = await Promise.all(jobs.map((job) => thumbs.make(job)));
      for (const [i, result] of results.entries()) {
        expect(result.sha256).toBe(jobs[i]!.sha256);
        if (/^(stall|crash|throw|wrong)/.test(names[i]!)) {
          expect(result.ok, names[i]).toBe(false);
          continue;
        }
        if (!result.ok) throw new Error(`${names[i]}: ${result.reason}`);
        const [r, g, b] = await centerPixel(result.lg);
        const want = files[i]!.color;
        expect([Math.abs(r - want.r), Math.abs(g - want.g), Math.abs(b - want.b)].every((d) => d <= 3), names[i]).toBe(true);
        expect(await size(result.lg)).toEqual({ width: files[i]!.width, height: 20 });
      }
      expect(results.filter((r) => !r.ok).map((r) => (r.ok ? "" : r.reason.split("(")[0]!.split(":")[0]))).toEqual(expect.arrayContaining([
        "썸네일을 만들다 멈췄어요",
        "썸네일 답이 다른 작업 번호로 와서 버렸어요",
      ]));
    } finally {
      await thumbs.close();
      await exif.close();
    }
    expect(thumbs.threadIds()).toEqual([]);
  }, 60_000);

  it("시간 초과가 잇달아 나면 멈추고, 사이에 하나라도 만들어지면 다시 센다", async () => {
    const exif = openExifReader();
    const thumbs = openThumbnailer({ exif, concurrency: 1, timeoutMs: 500, maxTimeouts: 2, workerUrl: new URL("./fixtures/fake-worker.ts", import.meta.url) });
    try {
      // 느린 파일이 띄엄띄엄 있으면 멈추지 않는다. e, f가 잇달아 시간 초과라 그 뒤의 g부터 만들지 않는다.
      const names = ["stall-a.png", "ok-b.png", "stall-c.png", "ok-d.png", "stall-e.png", "stall-f.png", "ok-g.png"];
      const files = await Promise.all(names.map((name, i) => colored(name, i)));
      const results: ThumbResult[] = [];
      for (const [i, f] of files.entries()) results.push(await thumbs.make(await jobFor(f.file, f.width, 20, createHash("sha256").update(names[i]!).digest("hex"))));
      expect(results.map((r) => r.ok)).toEqual([false, true, false, true, false, false, false]);
      expect(thumbs.halted()).toContain("다시 실행");
      expect(results[6]).toMatchObject({ ok: false, reason: expect.stringContaining("시간 초과가 2번 잇달아") });
    } finally {
      await thumbs.close();
      await exif.close();
    }
  }, 30_000);

  it("스레드를 장마다 바꿔도 close가 내리는 중인 스레드까지 기다린다", async () => {
    const exif = openExifReader();
    const thumbs = openThumbnailer({ exif, concurrency: 2, tasksPerWorker: 1 });
    try {
      const files = await Promise.all(Array.from({ length: 4 }, (_, i) => colored(`each-${i}.png`, i)));
      const results = await Promise.all(files.map((f, i) => jobFor(f.file, f.width, 20, createHash("sha256").update(`each-${i}`).digest("hex")).then((job) => thumbs.make(job))));
      expect(results.every((r) => r.ok)).toBe(true);
    } finally {
      // 마지막 답을 받자마자 그 스레드는 내리는 중이다. close가 그것을 기다리지 않으면 아직 남아 있다.
      await thumbs.close();
      await exif.close();
    }
    expect(thumbs.threadIds()).toEqual([]);
  }, 30_000);

  it("영상을 만들기 전에 ffmpeg 해시를 보고, 다르면 멈춘다", async () => {
    const exif = openExifReader();
    const fake = path.join(dir, "ffmpeg-fake");
    await writeFile(fake, "not ffmpeg");
    const thumbs = openThumbnailer({ exif, concurrency: 1, ffmpeg: fake });
    try {
      const file = path.join(dir, "hash.mp4");
      ffmpegMake(["-f", "lavfi", "-i", "color=c=red:s=64x32:d=0.2", "-c:v", "libx264", "-pix_fmt", "yuv420p", file]);
      expect(await thumbs.make(await jobFor(file, 64, 32))).toMatchObject({ ok: false });
      expect(thumbs.halted()).not.toBe(null);
      // 멈춘 뒤에는 사진도 만들지 않는다.
      const photo = await colored("after.png", 1);
      expect(await thumbs.make(await jobFor(photo.file, photo.width, 20))).toMatchObject({ ok: false, reason: thumbs.halted() });
    } finally {
      await thumbs.close();
      await exif.close();
    }
  }, 30_000);

  it("멈춘 ffmpeg는 그 파일만 시간 초과로 끝내고 프로세스를 남기지 않는다", async () => {
    const exif = openExifReader();
    const { openFrameReader } = await import("../src/ffmpeg.ts");
    const sleeper = path.join(dir, "sleep.mjs");
    await writeFile(sleeper, "setTimeout(() => {}, 60_000);\n");
    const frames = openFrameReader({ timeoutMs: 800, ffmpeg: [process.execPath, sleeper] });
    const thumbs = openThumbnailer({ exif, concurrency: 2, frames });
    try {
      const file = path.join(dir, "stall.mp4");
      ffmpegMake(["-f", "lavfi", "-i", "color=c=red:s=64x32:d=0.2", "-c:v", "libx264", "-pix_fmt", "yuv420p", file]);
      const result = await thumbs.make(await jobFor(file, 64, 32));
      expect(result).toMatchObject({ ok: false, reason: expect.stringContaining("시간 초과") });
      expect(frames.pids()).toEqual([]);
    } finally {
      frames.close();
      await thumbs.close();
      await exif.close();
    }
    if (process.platform !== "win32") {
      // 이 시험 프로세스의 자식 가운데 잠자는 가짜 ffmpeg가 남지 않았다.
      const children = (() => {
        try {
          return execFileSync("pgrep", ["-f", sleeper], { encoding: "utf8" }).trim();
        } catch {
          return "";
        }
      })();
      expect(children).toBe("");
    }
  }, 30_000);
});
