/**
 * 파일의 첫 바이트로 형식을 정한다. 확장자와 브라우저가 붙인 `type`은 믿지 않는다.
 * 여기서 받은 파일도 `media.ts`가 실제로 열어 봐야 올린다(Q15: 브라우저가 열 수 있는 것만).
 */

/** 판별에 읽는 앞부분. ISO BMFF의 `ftyp` 브랜드까지 들어온다. */
export const SNIFF_BYTES = 32;

export type Accepted = {
  ok: true;
  mime: string;
  /** R2 키에 쓰이는 확장자(api `findStorageKeys`가 파일 이름에서 읽는다). */
  extension: string;
  kind: "photo" | "video";
};
export type Rejected = { ok: false; reason: string };
export type Sniffed = Accepted | Rejected;

const FROM_PHONE = "폰에서 올려 주세요";

const startsWith = (bytes: Uint8Array, signature: readonly number[], at = 0) =>
  signature.every((byte, index) => bytes[at + index] === byte);
const ascii = (bytes: Uint8Array, from: number, to: number) => String.fromCharCode(...bytes.subarray(from, to));

/** HEIF 계열. 사파리는 열지만 크롬은 열지 못해서, 브라우저마다 결과가 갈리지 않게 늘 거절한다(Q15). */
const HEIF_BRANDS = new Set(["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1", "heif"]);
/** 앱(AVPlayer)이 재생하고 api가 형식을 그대로 내주는(`SERVED_TYPES`) 영상만 받는다. */
const MP4_BRANDS = new Set(["isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V ", "M4VP", "MSNV", "dash"]);
const RAW_EXTENSIONS = new Set([
  "dng",
  "cr2",
  "cr3",
  "nef",
  "nrw",
  "arw",
  "srf",
  "sr2",
  "raf",
  "orf",
  "rw2",
  "pef",
  "srw",
  "x3f",
  "3fr",
  "iiq",
]);

export function sniff(bytes: Uint8Array, fileName: string): Sniffed {
  const nameExtension = /\.([^.]+)$/.exec(fileName)?.[1]?.toLowerCase() ?? "";
  if (bytes.length === 0) return { ok: false, reason: "빈 파일이에요" };

  if (startsWith(bytes, [0xff, 0xd8, 0xff])) return { ok: true, mime: "image/jpeg", extension: "jpg", kind: "photo" };
  if (startsWith(bytes, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return { ok: true, mime: "image/png", extension: "png", kind: "photo" };
  }
  if (ascii(bytes, 0, 6) === "GIF87a" || ascii(bytes, 0, 6) === "GIF89a") {
    return { ok: true, mime: "image/gif", extension: "gif", kind: "photo" };
  }
  if (ascii(bytes, 0, 4) === "RIFF" && ascii(bytes, 8, 12) === "WEBP") {
    return { ok: true, mime: "image/webp", extension: "webp", kind: "photo" };
  }
  if (ascii(bytes, 4, 8) === "ftyp") {
    const brand = ascii(bytes, 8, 12);
    if (HEIF_BRANDS.has(brand)) return { ok: false, reason: `HEIC는 브라우저가 열지 못해서 썸네일을 만들 수 없어요. ${FROM_PHONE}` };
    if (brand === "avif" || brand === "avis") return { ok: true, mime: "image/avif", extension: "avif", kind: "photo" };
    if (brand === "qt  ") return { ok: true, mime: "video/quicktime", extension: "mov", kind: "video" };
    if (MP4_BRANDS.has(brand)) return { ok: true, mime: "video/mp4", extension: "mp4", kind: "video" };
    if (brand === "crx ") return rawRejected();
    return unknown();
  }
  // TIFF 머리. DNG, CR2, NEF, ARW 같은 RAW 대부분이 이 모양이다.
  if (startsWith(bytes, [0x49, 0x49, 0x2a, 0x00]) || startsWith(bytes, [0x4d, 0x4d, 0x00, 0x2a])) {
    return RAW_EXTENSIONS.has(nameExtension)
      ? rawRejected()
      : { ok: false, reason: `TIFF는 브라우저가 열지 못해서 썸네일을 만들 수 없어요. ${FROM_PHONE}` };
  }
  if (
    ascii(bytes, 0, 15) === "FUJIFILMCCD-RAW" ||
    startsWith(bytes, [0x49, 0x49, 0x52, 0x4f]) ||
    startsWith(bytes, [0x49, 0x49, 0x55, 0x00])
  ) {
    return rawRejected();
  }
  if (startsWith(bytes, [0x1a, 0x45, 0xdf, 0xa3])) return { ok: false, reason: "WebM은 앱에서 재생할 수 없어요. MP4나 MOV로 올려 주세요" };
  return unknown();
}

const rawRejected = (): Rejected => ({ ok: false, reason: `RAW는 브라우저가 열지 못해서 썸네일을 만들 수 없어요. ${FROM_PHONE}` });
const unknown = (): Rejected => ({ ok: false, reason: "사진이나 영상으로 읽을 수 없는 파일이에요" });

/** 같은 형식의 다른 이름. 이름이 이 중 하나로 끝나면 사용자가 붙인 그대로 둔다. */
const SAME_EXTENSIONS: Record<string, readonly string[]> = {
  jpg: ["jpg", "jpeg", "jpe"],
  mp4: ["mp4", "m4v"],
};

/**
 * 서버에 보낼 파일 이름. api가 이름의 확장자로 R2 키를 정하므로 내용과 다른 확장자는 고친다.
 * `사진.png`가 실제로 JPEG이면 `사진.jpg`로 올린다. 확장자가 없으면 붙인다.
 */
export function uploadName(fileName: string, extension: string): string {
  const match = /^(.*)\.([^.]+)$/.exec(fileName);
  const base = match?.[1] || fileName;
  const current = match?.[1] ? (match[2] ?? "").toLowerCase() : "";
  const allowed = SAME_EXTENSIONS[extension] ?? [extension];
  if (allowed.includes(current)) return fileName;
  return `${base}.${extension}`;
}
