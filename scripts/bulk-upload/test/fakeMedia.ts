/**
 * 썸네일 시험에 쓰는 가짜 사진과 영상. 실제 사진은 쓰지 않는다(AGENTS.md 0-8).
 *
 * 그림은 네 칸으로 나눈 색판이다. 왼쪽 위 빨강, 오른쪽 위 초록, 왼쪽 아래 파랑, 오른쪽 아래 노랑이라
 * 썸네일의 네 귀퉁이 색으로 방향을 읽는다("rgby"면 원래 방향).
 *
 * `fixtures/quad.heic`(64×32, 색 정보 nclx, 회전 칸 0)는 이 색판을, `fixtures/p3.heic`(64×32, Display P3 ICC)는
 * sRGB (60, 170, 90) 한 가지 색을 P3로 옮긴 판을 맥의 `sips`로 HEIC로 바꾼 것이다. 돌린 HEIC는 회전 칸(irot)의 바이트만 바꿔 시험 중에 만든다.
 */
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { stat } from "node:fs/promises";
import sharp, { type Sharp } from "sharp";
import { detectFormat } from "../../../web/src/upload/format.ts";
import { ffmpegPath } from "../src/ffmpeg.ts";
import type { ThumbJob } from "../src/thumbs.ts";

export const QUAD = { width: 64, height: 32 };

const COLORS = { r: [255, 0, 0], g: [0, 255, 0], b: [0, 0, 255], y: [255, 255, 0] } as const;

/** 네 칸 색판의 화소(RGB). */
export function quadPixels(width = QUAD.width, height = QUAD.height): Buffer {
  const data = Buffer.alloc(width * height * 3);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const color = [COLORS.r, COLORS.g, COLORS.b, COLORS.y][(x < width / 2 ? 0 : 1) + (y < height / 2 ? 0 : 2)]!;
      data.set(color, (y * width + x) * 3);
    }
  }
  return data;
}

export const quad = (width = QUAD.width, height = QUAD.height): Sharp => sharp(quadPixels(width, height), { raw: { width, height, channels: 3 } });

/** EXIF 방향을 적은 색판 JPEG. 화소는 돌리지 않고 방향 값만 적는다(카메라가 하는 것처럼). */
export const quadJpeg = (orientation = 1, width = QUAD.width, height = QUAD.height) =>
  quad(width, height).withMetadata({ orientation }).jpeg({ quality: 95 }).toBuffer();

/** 그림의 네 귀퉁이(각 칸의 가운데) 색을 r, g, b, y로 읽는다. 하나로 정할 수 없는 색은 "?"다. */
export async function corners(image: Buffer | Sharp): Promise<string> {
  const { data, info } = await (Buffer.isBuffer(image) ? sharp(image) : image).raw().toBuffer({ resolveWithObject: true });
  let out = "";
  for (const [fx, fy] of [[0.25, 0.25], [0.75, 0.25], [0.25, 0.75], [0.75, 0.75]] as const) {
    const at = (Math.floor(info.height * fy) * info.width + Math.floor(info.width * fx)) * info.channels;
    const pixel = [data[at]!, data[at + 1]!, data[at + 2]!];
    const name = Object.entries(COLORS).find(([, c]) => c.every((v, i) => Math.abs(v - pixel[i]!) < 80))?.[0];
    out += name ?? "?";
  }
  return out;
}

/** 그림 가운데 한 점의 RGB. */
export async function centerPixel(image: Buffer): Promise<[number, number, number]> {
  const { data, info } = await sharp(image).raw().toBuffer({ resolveWithObject: true });
  const at = (Math.floor(info.height / 2) * info.width + Math.floor(info.width / 2)) * info.channels;
  return [data[at]!, data[at + 1]!, data[at + 2]!];
}

export const size = async (image: Buffer) => {
  const meta = await sharp(image).metadata();
  return { width: meta.width, height: meta.height };
};

/** HEIC의 회전 칸(irot)을 바꾼다. `turns`는 반시계 방향 90도 단위다(HEIF 규격). */
export function withIrot(heic: Buffer, turns: 0 | 1 | 2 | 3): Buffer {
  const copy = Buffer.from(heic);
  const at = copy.indexOf("irot", 0, "latin1");
  if (at < 0) throw new Error("irot 칸이 없다");
  copy[at + 4] = turns;
  return copy;
}

/** HEIC 색 정보(nclx)의 색 영역 번호를 바꾼다. 화소는 그대로다. */
export function withPrimaries(heic: Buffer, primaries: number): Buffer {
  const copy = Buffer.from(heic);
  const at = copy.indexOf("nclx", 0, "latin1");
  if (at < 0) throw new Error("nclx 칸이 없다");
  copy.writeUInt16BE(primaries, at + 4);
  return copy;
}

/**
 * 캐논 CR2 모양의 가짜 RAW. TIFF 머리에 방향과 미리보기 JPEG(IFD0의 띠)만 있다. exiftool은 이것을 CR2로 읽고
 * 미리보기를 `PreviewImage`로 꺼낸다. 진짜 RAW 화소는 없다.
 */
export function fakeCr2(preview: Buffer, orientation: number | null): Buffer {
  const strings: Buffer[] = [];
  const entries: [number, number, number, number][] = [];
  const headerAndIfd = 8 + 2 + 9 * 12 + 4;
  let offset = headerAndIfd;
  const place = (bytes: Buffer) => {
    const at = offset;
    strings.push(bytes, Buffer.alloc(bytes.length % 2));
    offset += bytes.length + (bytes.length % 2);
    return at;
  };
  const make = Buffer.from("Canon\0", "latin1");
  const model = Buffer.from("Canon EOS 5D\0", "latin1");
  entries.push([0x100, 3, 1, 64], [0x101, 3, 1, 32], [0x103, 3, 1, 6], [0x10f, 2, make.length, place(make)], [0x110, 2, model.length, place(model)]);
  entries.push([0x111, 4, 1, place(preview)]);
  if (orientation !== null) entries.push([0x112, 3, 1, orientation]);
  entries.push([0x117, 4, 1, preview.length]);
  const ifd = Buffer.alloc(headerAndIfd - 8);
  ifd.writeUInt16LE(entries.length, 0);
  entries.forEach(([tag, type, count, value], index) => {
    const at = 2 + index * 12;
    ifd.writeUInt16LE(tag, at);
    ifd.writeUInt16LE(type, at + 2);
    ifd.writeUInt32LE(count, at + 4);
    if (type === 3 && count === 1) ifd.writeUInt16LE(value, at + 8);
    else ifd.writeUInt32LE(value, at + 8);
  });
  return Buffer.concat([Buffer.from([0x49, 0x49, 0x2a, 0, 8, 0, 0, 0]), ifd, ...strings]);
}

/** ffmpeg-static으로 시험용 영상을 만든다. 시험 폴더 안에만 쓴다. */
export function ffmpegMake(args: string[]): void {
  execFileSync(ffmpegPath(), ["-hide_banner", "-loglevel", "error", "-y", ...args], { stdio: "pipe", windowsHide: true });
}

/** 디스크의 파일로 썸네일 일을 만든다. 크기는 사진 정보(S2)가 읽었을 돌린 뒤 크기를 넣는다. */
export async function jobFor(path: string, width: number, height: number, sha256 = "a".repeat(64)): Promise<ThumbJob> {
  const bytes = readFileSync(path);
  const info = await stat(path);
  const format = detectFormat(bytes.subarray(0, 32), path);
  if (format === null) throw new Error(`형식을 모른다: ${path}`);
  return {
    sha256,
    width,
    height,
    source: { path, size: info.size, mtimeMs: info.mtimeMs, sha256: createHash("sha256").update(bytes).digest("hex"), format },
  };
}

/** 그림에 붙은 ICC 프로필의 이름(`desc` 태그). 프로필이 없으면 `null`. */
export async function profileName(image: Buffer): Promise<string | null> {
  const icc = (await sharp(image).metadata()).icc;
  if (icc === undefined) return null;
  for (let i = 0; i < icc.readUInt32BE(128); i++) {
    const entry = 132 + i * 12;
    if (icc.toString("latin1", entry, entry + 4) !== "desc") continue;
    const offset = icc.readUInt32BE(entry + 4);
    if (icc.toString("latin1", offset, offset + 4) === "mluc") {
      const start = offset + icc.readUInt32BE(offset + 24);
      return Buffer.from(icc.subarray(start, start + icc.readUInt32BE(offset + 20))).swap16().toString("utf16le");
    }
    return icc.toString("latin1", offset + 12, offset + 12 + icc.readUInt32BE(offset + 8)).replace(/\0.*$/s, "");
  }
  return "";
}

/** 프로필을 무시한 화소 값(파일에 적힌 그대로). */
export async function storedPixel(image: Buffer): Promise<[number, number, number]> {
  const { data, info } = await sharp(image, { ignoreIcc: true }).raw().toBuffer({ resolveWithObject: true });
  const at = (Math.floor(info.height / 2) * info.width + Math.floor(info.width / 2)) * info.channels;
  return [data[at]!, data[at + 1]!, data[at + 2]!];
}
