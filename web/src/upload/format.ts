/**
 * 파일의 첫 바이트로 형식을 알아본다. 확장자는 TIFF 머리의 RAW를 가를 때만 본다.
 * 받을지 말지는 정하지 않는다. 웹은 브라우저가 여는 것만(`sniff.ts`), 컴퓨터 올리기 스크립트(scripts/bulk-upload)는
 * 썸네일을 만들 수 있는 것을 받아서, 알아보기만 여기에 함께 둔다.
 */

/** 판별에 읽는 앞부분. ISO BMFF의 `ftyp` 브랜드까지 들어온다. */
export const SNIFF_BYTES = 32;

export type FormatName = "jpeg" | "png" | "gif" | "webp" | "avif" | "heif" | "mov" | "mp4" | "tiff" | "raw" | "webm";

export type DetectedFormat = {
  format: FormatName;
  mime: string;
  /** R2 키에 쓰이는 확장자(api `findStorageKeys`가 파일 이름에서 읽는다). */
  extension: string;
  kind: "photo" | "video";
};

const startsWith = (bytes: Uint8Array, signature: readonly number[], at = 0) =>
  signature.every((byte, index) => bytes[at + index] === byte);
const ascii = (bytes: Uint8Array, from: number, to: number) => String.fromCharCode(...bytes.subarray(from, to));

/** HEIF 계열 브랜드. HEVC로 압축한 것은 HEIC로 부른다. */
const HEIC_BRANDS = new Set(["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs"]);
const HEIF_BRANDS = new Set(["mif1", "msf1", "heif"]);
/** 앱(AVPlayer)이 재생하고 api가 형식을 그대로 내주는(`SERVED_TYPES`) 영상의 브랜드. */
const MP4_BRANDS = new Set(["isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V ", "M4VP", "MSNV", "dash"]);

/** 카메라 RAW의 확장자와 MIME. 앱의 `UTType.preferredMIMEType`과 같은 이름을 쓴다. */
export const RAW_TYPES = {
  dng: "image/x-adobe-dng",
  cr2: "image/x-canon-cr2",
  cr3: "image/x-canon-cr3",
  nef: "image/x-nikon-nef",
  nrw: "image/x-nikon-nrw",
  arw: "image/x-sony-arw",
  srf: "image/x-sony-srf",
  sr2: "image/x-sony-sr2",
  raf: "image/x-fuji-raf",
  orf: "image/x-olympus-orf",
  rw2: "image/x-panasonic-rw2",
  pef: "image/x-pentax-pef",
  srw: "image/x-samsung-srw",
  x3f: "image/x-sigma-x3f",
  "3fr": "image/x-hasselblad-3fr",
  iiq: "image/x-phaseone-iiq",
} as const satisfies Record<string, string>;

type RawExtension = keyof typeof RAW_TYPES;
/** `in`은 `toString` 같은 물려받은 이름도 참이라 `hasOwn`으로 본다. */
const isRawExtension = (extension: string): extension is RawExtension => Object.hasOwn(RAW_TYPES, extension);
const raw = (extension: RawExtension): DetectedFormat => ({ format: "raw", mime: RAW_TYPES[extension], extension, kind: "photo" });

/** 알아보지 못하면 `null`. 빈 파일도 `null`이다. */
export function detectFormat(bytes: Uint8Array, fileName: string): DetectedFormat | null {
  const nameExtension = /\.([^.]+)$/.exec(fileName)?.[1]?.toLowerCase() ?? "";

  if (startsWith(bytes, [0xff, 0xd8, 0xff])) return { format: "jpeg", mime: "image/jpeg", extension: "jpg", kind: "photo" };
  if (startsWith(bytes, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return { format: "png", mime: "image/png", extension: "png", kind: "photo" };
  }
  if (ascii(bytes, 0, 6) === "GIF87a" || ascii(bytes, 0, 6) === "GIF89a") {
    return { format: "gif", mime: "image/gif", extension: "gif", kind: "photo" };
  }
  if (ascii(bytes, 0, 4) === "RIFF" && ascii(bytes, 8, 12) === "WEBP") {
    return { format: "webp", mime: "image/webp", extension: "webp", kind: "photo" };
  }
  if (ascii(bytes, 4, 8) === "ftyp") {
    const brand = ascii(bytes, 8, 12);
    if (HEIC_BRANDS.has(brand)) return { format: "heif", mime: "image/heic", extension: "heic", kind: "photo" };
    if (HEIF_BRANDS.has(brand)) return { format: "heif", mime: "image/heif", extension: "heif", kind: "photo" };
    if (brand === "avif" || brand === "avis") return { format: "avif", mime: "image/avif", extension: "avif", kind: "photo" };
    if (brand === "qt  ") return { format: "mov", mime: "video/quicktime", extension: "mov", kind: "video" };
    if (MP4_BRANDS.has(brand)) return { format: "mp4", mime: "video/mp4", extension: "mp4", kind: "video" };
    if (brand === "crx ") return raw("cr3");
    return null;
  }
  // TIFF 머리. DNG, CR2, NEF, ARW 같은 RAW 대부분이 이 모양이라 확장자로 가른다.
  if (startsWith(bytes, [0x49, 0x49, 0x2a, 0x00]) || startsWith(bytes, [0x4d, 0x4d, 0x00, 0x2a])) {
    if (isRawExtension(nameExtension)) return raw(nameExtension);
    return { format: "tiff", mime: "image/tiff", extension: "tif", kind: "photo" };
  }
  if (ascii(bytes, 0, 15) === "FUJIFILMCCD-RAW") return raw("raf");
  if (startsWith(bytes, [0x49, 0x49, 0x52, 0x4f])) return raw("orf");
  if (startsWith(bytes, [0x49, 0x49, 0x55, 0x00])) return raw("rw2");
  if (startsWith(bytes, [0x1a, 0x45, 0xdf, 0xa3])) return { format: "webm", mime: "video/webm", extension: "webm", kind: "video" };
  return null;
}
