/**
 * 파일의 첫 바이트로 형식을 정한다. 확장자와 브라우저가 붙인 `type`은 믿지 않는다. 알아보기는 `format.ts`가 하고,
 * 여기서는 브라우저가 열 수 있는 것만 받는다(Q15). 받은 파일도 `media.ts`가 실제로 열어 봐야 올린다.
 */
import { detectFormat } from "./format.ts";

export { SNIFF_BYTES } from "./format.ts";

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

export function sniff(bytes: Uint8Array, fileName: string): Sniffed {
  if (bytes.length === 0) return { ok: false, reason: "빈 파일이에요" };
  const detected = detectFormat(bytes, fileName);
  if (detected === null) return { ok: false, reason: "사진이나 영상으로 읽을 수 없는 파일이에요" };
  const { format, mime, extension, kind } = detected;
  switch (format) {
    // HEIF 계열. 사파리는 열지만 크롬은 열지 못해서, 브라우저마다 결과가 갈리지 않게 늘 거절한다(Q15).
    case "heif":
      return { ok: false, reason: `HEIC는 브라우저가 열지 못해서 썸네일을 만들 수 없어요. ${FROM_PHONE}` };
    case "raw":
      return { ok: false, reason: `RAW는 브라우저가 열지 못해서 썸네일을 만들 수 없어요. ${FROM_PHONE}` };
    case "tiff":
      return { ok: false, reason: `TIFF는 브라우저가 열지 못해서 썸네일을 만들 수 없어요. ${FROM_PHONE}` };
    case "webm":
      return { ok: false, reason: "WebM은 앱에서 재생할 수 없어요. MP4나 MOV로 올려 주세요" };
    default:
      return { ok: true, mime, extension, kind };
  }
}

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
