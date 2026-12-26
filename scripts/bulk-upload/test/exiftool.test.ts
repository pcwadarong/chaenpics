/**
 * 실제 exiftool과 ffprobe로 작은 가짜 파일을 읽는다. 한글, 공백, `-`로 시작하는 이름, 260자 넘는 경로가 그대로 넘어가는지,
 * 한 파일이 멈춰도 다음 파일을 읽고 끝나면 프로세스가 남지 않는지 본다. 윈도우 러너에서도 돈다(멈춤 시험만 맥, 리눅스).
 *
 * 날짜, GPS, ContentIdentifier는 시험이 임시 사본에 exiftool로 적어 넣는다. 스크립트 코드(src)는 쓰지 않는다.
 * 애플 제조사 정보(HEIC의 ContentIdentifier)는 없으면 만들 수 없어서 MOV 쪽만 적는다.
 */
import { execFileSync } from "node:child_process";
import { copyFile, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { ExifTool } from "exiftool-vendored";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { type ExifReader, openExifReader } from "../src/exiftool.ts";
import { argumentPath, ffprobe, videoInfo } from "../src/ffprobe.ts";

const fixture = (name: string) => new URL(`./fixtures/${name}`, import.meta.url);
const alive = (pid: number) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

let base: string;
const names: Record<string, string> = {};

beforeAll(async () => {
  base = await mkdtemp(path.join(tmpdir(), "bulk-exif-"));
  const korean = path.join(base, "한글 폴더 (1)");
  // 이름 하나 50자 남짓 × 6단 = 300자가 넘는다. 윈도우의 MAX_PATH(260)를 넘긴다.
  const long = path.join(base, ...Array.from({ length: 6 }, (_, i) => `${i}_아주 긴 폴더 이름_${"x".repeat(40)}`));
  await mkdir(korean, { recursive: true });
  await mkdir(long, { recursive: true });
  names.jpeg = path.join(korean, "사진 1.jpg");
  names.dash = path.join(korean, "-overwrite_original.jpg");
  names.tag = path.join(korean, "-Comment=x.jpg");
  names.live = path.join(korean, "IMG_0001.MOV");
  names.rotated = path.join(korean, "-회전 영상.mov");
  names.longJpeg = path.join(long, "긴 경로 사진.jpg");
  names.longMov = path.join(long, "긴 경로 영상.mov");
  names.broken = path.join(korean, "깨짐.jpg");
  for (const [key, from] of [["jpeg", "tiny.jpg"], ["dash", "tiny.jpg"], ["tag", "tiny.jpg"], ["live", "tiny.mov"], ["rotated", "rot.mov"], ["longJpeg", "tiny.jpg"], ["longMov", "rot.mov"]] as const) {
    await copyFile(fixture(from), names[key]!);
  }
  await writeFile(names.broken!, "JPEG가 아닌 글자");

  // 시험용 사본에만 정보를 적는다.
  const writer = new ExifTool();
  try {
    await writer.write(names.jpeg!, { DateTimeOriginal: "2024:07:02 14:30:00", GPSLatitude: -33.86, GPSLongitude: 151.21, "Orientation#": 6 } as never, ["-overwrite_original"]);
    await writer.write(names.live!, { "Keys:ContentIdentifier": "F1E2D3C4-0000-4000-8000-000000000001", "Keys:CreationDate": "2024:10:02 14:30:00+09:00" } as never, ["-overwrite_original"]);
  } finally {
    await writer.end();
  }
}, 60_000);

afterAll(async () => {
  await rm(base, { recursive: true, force: true });
});

describe("exiftool", () => {
  let exif: ExifReader;
  beforeAll(() => {
    exif = openExifReader({ timeoutMs: 2_000 });
  });
  afterAll(async () => {
    await exif.close();
  });

  it("한글, 공백, 괄호가 든 경로의 날짜, GPS(남반구), 방향을 읽는다", async () => {
    const tags = (await exif.read(names.jpeg!)) as Record<string, unknown>;
    expect(tags.GPSLatitude).toBe(-33.86);
    expect(tags.GPSLongitude).toBe(151.21);
    expect(tags.Orientation).toBe(6);
    expect(tags.tz).toBe("Australia/Sydney");
    expect(String((tags.DateTimeOriginal as { rawValue?: string }).rawValue)).toBe("2024:07:02 14:30:00");
  }, 30_000);

  it("이름이 -로 시작하거나 =가 든 파일도 그 파일로 읽는다(인자로 읽히지 않는다)", async () => {
    for (const file of [names.dash!, names.tag!]) {
      const tags = (await exif.read(file)) as Record<string, unknown>;
      expect(tags.FileName).toBe(path.basename(file));
      expect(tags.ImageWidth).toBe(32);
    }
  }, 30_000);

  it("라이브 영상의 ContentIdentifier와 시차가 붙은 QuickTime 날짜", async () => {
    const tags = (await exif.read(names.live!)) as Record<string, unknown>;
    expect(tags.ContentIdentifier).toBe("F1E2D3C4-0000-4000-8000-000000000001");
    expect((tags.CreationDate as { rawValue?: string }).rawValue).toBe("2024:10:02 14:30:00+09:00");
  }, 30_000);

  it("260자 넘는 경로", async () => {
    expect(names.longJpeg!.length).toBeGreaterThan(260);
    const tags = (await exif.read(names.longJpeg!)) as Record<string, unknown>;
    expect(tags.ImageWidth).toBe(32);
  }, 30_000);

  it("사진이 아닌 파일은 크기 없이 읽힌다(계획이 못 올림으로 둔다)", async () => {
    const tags = (await exif.read(names.broken!)) as Record<string, unknown>;
    expect(tags.ImageWidth).toBeUndefined();
  }, 30_000);
});

describe.skipIf(process.platform === "win32")("멈추는 파일", () => {
  it("그 파일만 시간 초과로 못 읽고, 다음 파일은 읽고, 닫으면 프로세스가 남지 않는다", async () => {
    // 쓰는 쪽이 없는 FIFO는 여는 순간 멈춘다. 멈춘 파일을 흉내 낸다.
    const fifo = path.join(base, "멈춤.jpg");
    execFileSync("mkfifo", [fifo]);
    const exif = openExifReader({ timeoutMs: 1_500 });
    let pids: number[] = [];
    try {
      await expect(exif.read(fifo)).rejects.toThrow(/timeout/i);
      const tags = (await exif.read(names.jpeg!)) as Record<string, unknown>;
      expect(tags.ImageWidth).toBe(32);
      pids = exif.pids();
      expect(pids.length).toBeGreaterThan(0);
      await expect(ffprobe({ timeoutMs: 1_500 })(fifo)).rejects.toThrow("시간 초과");
    } finally {
      await exif.close();
    }
    expect(exif.pids()).toEqual([]);
    await new Promise((resolve) => setTimeout(resolve, 200));
    for (const pid of pids) expect(alive(pid), `exiftool ${pid}`).toBe(false);
  }, 30_000);
});

describe("홈 폴더의 exiftool 설정", () => {
  // 설정 파일이 덧붙이는 태그. 읽히면 PC마다 exif_json과 읽는 값이 달라진다.
  const CONFIG = `%Image::ExifTool::UserDefined = ('Image::ExifTool::Composite' => { ConfigLoaded => { Require => 'FileName', ValueConv => '"yes"' } });\n1;\n`;
  let previous: string | undefined;
  let home: string;
  beforeAll(async () => {
    home = await mkdtemp(path.join(tmpdir(), "bulk-exif-home-"));
    await writeFile(path.join(home, ".ExifTool_config"), CONFIG);
    previous = process.env.EXIFTOOL_HOME;
    process.env.EXIFTOOL_HOME = home;
  });
  afterAll(async () => {
    if (previous === undefined) Reflect.deleteProperty(process.env, "EXIFTOOL_HOME");
    else process.env.EXIFTOOL_HOME = previous;
    await rm(home, { recursive: true, force: true });
  });

  it("읽지 않는다(그냥 띄운 exiftool은 읽어서 시험이 설정을 제대로 둔 것을 확인한다)", async () => {
    const plain = new ExifTool();
    const reader = openExifReader();
    try {
      expect((await plain.read(names.jpeg!)) as unknown as Record<string, unknown>).toHaveProperty("ConfigLoaded", "yes");
      expect((await reader.read(names.jpeg!)) as unknown as Record<string, unknown>).not.toHaveProperty("ConfigLoaded");
    } finally {
      await plain.end();
      await reader.close();
    }
  }, 30_000);
});

describe("ffprobe", () => {
  const probe = ffprobe();

  it("회전한 영상은 가로세로를 바꾸고 길이를 밀리초로", async () => {
    expect(await probe(names.rotated!)).toEqual({ width: 16, height: 32, durationMs: 500 });
    expect(await probe(names.live!)).toEqual({ width: 32, height: 16, durationMs: 500 });
  }, 30_000);

  it("260자 넘는 경로", async () => {
    expect(await probe(names.longMov!)).toEqual({ width: 16, height: 32, durationMs: 500 });
  }, 30_000);

  it("영상이 아니면 이유와 함께 못 읽음", async () => {
    await expect(probe(names.broken!)).rejects.toThrow(/영상/);
  }, 30_000);

  it("표지 그림(attached_pic) 스트림은 건너뛰고 실제 영상의 크기를 쓴다", () => {
    const output = {
      streams: [
        { width: 600, height: 600, disposition: { attached_pic: 1 } },
        { width: 1920, height: 1080, disposition: { attached_pic: 0 } },
      ],
      format: { duration: "1.5" },
    };
    expect(videoInfo(output)).toEqual({ width: 1920, height: 1080, durationMs: 1500 });
    expect(videoInfo({ streams: [{ width: 600, height: 600, disposition: { attached_pic: 1 } }] })).toBeNull();
  });

  it("윈도우에서 긴 경로만 \\\\?\\를 붙인다", () => {
    expect(argumentPath("C:\\사진\\a.mov", "win32")).toBe("C:\\사진\\a.mov");
    const long = `C:\\${"가".repeat(300)}\\a.mov`;
    expect(argumentPath(long, "win32")).toBe(`\\\\?\\${long}`);
  });
});
