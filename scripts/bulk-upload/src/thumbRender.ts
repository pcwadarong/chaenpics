/**
 * 썸네일 두 장을 그리는 계산. 작업 스레드(`thumbWorker.ts`) 안에서만 부른다. 사진을 풀고 줄이는 무거운 계산(sharp, HEIC 풀기)만
 * 하고 다른 프로그램(ffmpeg, exiftool)은 띄우지 않는다. 스레드를 죽여도 남는 프로세스가 없게 하려는 것이다(`thumbs.ts`).
 *
 *   파일 읽기(읽기 전용) + SHA-256 확인 ─→ 풀기, 방향 ─→ 흰 바탕, 색 공간 정하기, 큰 썸네일 크기 안으로 ─→ 정해 둔 크기 두 장 JPEG
 *
 * 색은 앱(`ios/Chaenpics/Import/Thumbnails.swift`의 `canvas`)과 같은 규칙이다. 8비트로 그릴 수 있는 RGB 색 공간(Display P3 등)은
 * 프로필을 붙인 채 값을 그대로 두고, HDR(PQ, HLG), 흑백, CMYK는 sRGB로 옮긴다. 프로필이 없는 그림은 sRGB로 본다.
 * 썸네일은 한 번 올리면 바꾸지 않아서, 앱으로 올린 같은 사진과 색이 같아야 한다.
 */
import { createHash } from "node:crypto";
import { constants } from "node:fs";
import { open } from "node:fs/promises";
import { crc32, deflateSync } from "node:zlib";
import decodeHeic from "heic-decode";
import sharp, { type Sharp } from "sharp";
import { JPEG_QUALITY } from "../../../web/src/upload/fit.ts";

export type Size = { width: number; height: number };

/** 흰 바탕. 앱(`Thumbnails.writeJPEG`)과 웹(`media.ts`)도 투명한 곳을 흰색으로 채운다. */
const MATTE = "#ffffff";

export type WorkerSource =
  /** sharp가 바로 여는 사진(JPEG, PNG, WebP, GIF, AVIF, TIFF). 파일을 읽어 해시를 확인한 뒤 푼다. */
  | { kind: "file"; path: string; size: number; sha256: string }
  /** HEIC. `icc`는 파일의 색 프로필, "p3"는 색 정보(nclx)가 Display P3라는 뜻, `null`은 sRGB로 본다. */
  | { kind: "heic"; path: string; size: number; sha256: string; icc: Uint8Array | "p3" | null }
  /** 이미 꺼낸 그림(RAW 안의 JPEG, 영상 첫 장 PNG). */
  | { kind: "bytes"; bytes: Uint8Array };

export type Orientation =
  /** 그림의 EXIF 방향을 적용한다. */
  | "auto"
  /** 이미 돌린 그림이다(HEIF는 libheif가, 영상은 ffmpeg가 돌린다). */
  | "none"
  /**
   * RAW 안의 JPEG. 그림 자신의 방향과 RAW의 방향(`raw`, 없으면 `null`) 가운데 있는 것을 한 번 적용한다.
   * 둘 다 있는데 다르면 어느 쪽이 맞는지 몰라 만들지 않는다. 180도나 거울로 어긋나면 모양 검사로 못 잡는다.
   */
  | { raw: number | null };

export type WorkerTask = {
  source: WorkerSource;
  orientation: Orientation;
  lg: Size;
  sm: Size;
  /** 영상 첫 장이 한 가지 색인지 잰다. */
  measureUniform: boolean;
};

export type WorkerAnswer =
  | {
      ok: true;
      lg: Uint8Array;
      sm: Uint8Array;
      /** 돌린 뒤 큰 썸네일 크기 안으로 줄인 모양. 가로세로비를 사진 정보와 견준다. */
      shape: Size;
      /** 푼 그림의 돌린 뒤 크기. */
      decoded: Size;
      uniform: boolean;
    }
  | { ok: false; reason: string };

/** 스레드에 보내는 작업과 받는 답. 답에는 받은 작업 번호를 그대로 붙인다. 번호가 다르면 받는 쪽이 버린다(`thumbPool.ts`). */
export type WorkerRequest = { id: number; task: WorkerTask };
export type WorkerReply = { id: number; answer: WorkerAnswer };

sharp.cache(false);
// 스레드마다 libvips가 코어 수만큼 일꾼을 띄우지 않게 한다. 동시에 몇 장을 만들지는 스레드 수가 정한다.
sharp.concurrency(1);

class Refusal extends Error {}

/** 원본을 읽기 전용으로 열어 통째로 읽고, 계획의 크기와 SHA-256이 맞는지 본다. 다르면 다른 내용의 썸네일이 된다. */
async function readChecked(path: string, size: number, sha256: string): Promise<Buffer> {
  const handle = await open(path, constants.O_RDONLY);
  try {
    const buffer = Buffer.allocUnsafe(size);
    let filled = 0;
    while (filled < size) {
      const { bytesRead } = await handle.read(buffer, filled, size - filled, null);
      if (bytesRead === 0) break;
      filled += bytesRead;
    }
    const { bytesRead: more } = await handle.read(Buffer.alloc(1), 0, 1, null);
    if (filled !== size || more !== 0) throw new Refusal("계획을 만든 뒤 파일이 바뀌었어요");
    if (createHash("sha256").update(buffer).digest("hex") !== sha256) throw new Refusal("계획을 만든 뒤 파일 내용이 바뀌었어요");
    return buffer;
  } finally {
    await handle.close();
  }
}

/** EXIF 방향 1~8을 그대로 적용한다. sharp의 `autoOrient`와 같은 결과다(`test/thumbs.test.ts`가 여덟 가지를 견준다). */
export function orient(image: Sharp, orientation: number): Sharp {
  switch (orientation) {
    case 2: return image.flop();
    case 3: return image.rotate(180);
    case 4: return image.flip();
    case 5: return image.rotate(90).flip();
    case 6: return image.rotate(90);
    case 7: return image.rotate(90).flop();
    case 8: return image.rotate(270);
    default: return image;
  }
}

/** PNG에 ICC 색 프로필(iCCP)을 붙인다. 풀어 낸 HEIC 화소에 원래 색 공간을 알려, 썸네일에 그 프로필이 붙게 하려는 것이다. */
export function withIcc(png: Buffer, icc: Uint8Array): Buffer {
  const IHDR_END = 8 + 25;
  const data = Buffer.concat([Buffer.from("icc\0\0", "latin1"), deflateSync(icc)]);
  const type = Buffer.from("iCCP", "latin1");
  const chunk = Buffer.alloc(12 + data.length);
  chunk.writeUInt32BE(data.length, 0);
  type.copy(chunk, 4);
  data.copy(chunk, 8);
  chunk.writeUInt32BE(crc32(Buffer.concat([type, data])), 8 + data.length);
  return Buffer.concat([png.subarray(0, IHDR_END), chunk, png.subarray(IHDR_END)]);
}

let p3Profile: Buffer | undefined;
/** sharp(libvips)에 든 Display P3 프로필. 색 정보가 nclx로만 적힌 HEIC에 붙인다. 프로필 없이 P3 값만 남지 않게 한다. */
async function displayP3(): Promise<Buffer> {
  p3Profile ??= (await sharp({ create: { width: 1, height: 1, channels: 3, background: "#000" } }).withIccProfile("p3").png().toBuffer().then((png) => sharp(png).metadata())).icc;
  if (p3Profile === undefined) throw new Error("Display P3 프로필을 만들지 못했어요");
  return p3Profile;
}

/** HEIC를 풀어 원래 색 공간이 붙은 PNG로. 큰 썸네일 크기 안으로 먼저 줄여 메모리를 덜 쓴다. 방향은 libheif가 이미 적용했다. */
async function heicImage(bytes: Buffer, icc: Uint8Array | "p3" | null, lg: Size): Promise<{ image: Sharp; decoded: Size }> {
  const images = await decodeHeic.all({ buffer: bytes });
  try {
    // 대표 사진을 가릴 수 없는 파일(사진이 여러 장 든 HEIF)은 엉뚱한 장을 썸네일로 쓰지 않게 거절한다.
    if (images.length !== 1) throw new Refusal(`HEIC 안에 사진이 ${images.length}장이라 어느 것이 대표인지 몰라요`);
    const { width, height, data } = await images[0]!.decode();
    const pixels = Buffer.from(data.buffer, data.byteOffset, data.byteLength);
    const shrunk = await sharp(pixels, { raw: { width, height, channels: 4 } })
      .resize(lg.width, lg.height, { fit: "inside", withoutEnlargement: true })
      .png({ compressionLevel: 0 })
      .toBuffer();
    const profile = icc === "p3" ? await displayP3() : icc;
    return { image: sharp(profile === null ? shrunk : withIcc(shrunk, profile)), decoded: { width, height } };
  } finally {
    images.dispose();
  }
}

const turned = (size: Size, orientation: number | undefined): Size =>
  orientation !== undefined && orientation >= 5 ? { width: size.height, height: size.width } : size;

async function opened(task: WorkerTask): Promise<{ image: Sharp; decoded: Size }> {
  const { source, orientation } = task;
  if (source.kind === "heic") return heicImage(await readChecked(source.path, source.size, source.sha256), source.icc, task.lg);
  const bytes = source.kind === "file" ? await readChecked(source.path, source.size, source.sha256) : Buffer.from(source.bytes.buffer, source.bytes.byteOffset, source.bytes.byteLength);
  // 잘린 파일은 거절한다(`error`는 `truncated`를 포함). 카메라 JPEG에 흔한 사소한 경고는 받는다.
  const options = { failOn: "error" as const };
  const meta = await sharp(bytes, options).metadata();
  const own = meta.orientation;
  const size = { width: meta.width, height: meta.pageHeight ?? meta.height };
  if (orientation === "none") return { image: sharp(bytes, options), decoded: size };
  if (orientation === "auto") return { image: sharp(bytes, { ...options, autoOrient: true }), decoded: turned(size, own) };
  const { raw } = orientation;
  if (own !== undefined && raw !== null && own !== raw) {
    throw new Refusal(`RAW의 방향(${raw})과 안에 든 미리보기의 방향(${own})이 달라 어느 쪽이 맞는지 몰라요`);
  }
  const use = own ?? raw ?? 1;
  return { image: orient(sharp(bytes, options), use), decoded: turned(size, use) };
}

/** ICC 프로필의 `cicp` 태그가 PQ(16)나 HLG(18)를 적었는지. 앱의 `CGColorSpaceUsesITUR_2100TF`에 맞춘다. */
function hdrProfile(icc: Buffer): boolean {
  const count = icc.readUInt32BE(128);
  for (let i = 0; i < count && 132 + i * 12 + 12 <= icc.length; i++) {
    const entry = 132 + i * 12;
    if (icc.toString("latin1", entry, entry + 4) !== "cicp") continue;
    const offset = icc.readUInt32BE(entry + 4);
    const transfer = icc[offset + 9];
    return transfer === 16 || transfer === 18;
  }
  return false;
}

/** 붙은 프로필을 지킬지. RGB 프로필이고 HDR이 아니면 지킨다. 흑백, CMYK, 프로필 없음, HDR은 sRGB로 간다. */
export function keepsProfile(meta: { icc?: Buffer; channels?: number }): boolean {
  const icc = meta.icc;
  if (icc === undefined || icc.length < 132 || (meta.channels ?? 0) < 3) return false;
  return icc.toString("latin1", 16, 20) === "RGB " && !hdrProfile(icc);
}

export async function makeThumbs(task: WorkerTask): Promise<WorkerAnswer> {
  try {
    const { image, decoded } = await opened(task);
    const keep = keepsProfile(await image.metadata());
    // 흰 바탕에 놓는다. 지키는 프로필이면 값을 옮기지 않고 프로필을 그대로 붙이고, 아니면 sRGB 8비트로 옮긴다.
    const placed = image.resize(task.lg.width, task.lg.height, { fit: "inside", withoutEnlargement: true }).flatten({ background: MATTE });
    const { data: png, info } = await (keep ? placed.keepIccProfile() : placed.toColourspace("srgb"))
      .png({ compressionLevel: 0 })
      .toBuffer({ resolveWithObject: true });
    const jpeg = (size: Size) => {
      const resized = sharp(png).resize(size.width, size.height, { fit: "fill" });
      return (keep ? resized.keepIccProfile() : resized).jpeg({ quality: Math.round(JPEG_QUALITY * 100) }).toBuffer();
    };
    const [lg, sm] = await Promise.all([jpeg(task.lg), jpeg(task.sm)]);
    let uniform = false;
    if (task.measureUniform) uniform = (await sharp(png).stats()).channels.slice(0, 3).every((channel) => channel.stdev < 2);
    return { ok: true, lg, sm, shape: { width: info.width, height: info.height }, decoded, uniform };
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    return { ok: false, reason: error instanceof Refusal ? message : `그림을 풀지 못했어요: ${message}` };
  }
}
