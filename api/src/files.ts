import type { ReadableBucket } from "./env.ts";
import { ApiError } from "./errors.ts";

const KEY_COLUMNS = { original: "r2_key", thumb_sm: "thumb_sm_key", thumb_lg: "thumb_lg_key" } as const;

/** `*` 또는 쉼표로 이은 ETag 목록. */
const ETAGS = /^(\*|(W\/)?"[^"]*"(\s*,\s*(W\/)?"[^"]*")*)$/;

export type FileName = keyof typeof KEY_COLUMNS;

/**
 * 사진의 파일을 R2에서 받는 대로 흘려보낸다. 키는 DB에서 찾고 요청에서는 받지 않는다.
 * 휴지통에 있는 사진도 준다. 사진 정보는 있는데 파일이 없으면 `file_not_found`로 `photo_not_found`와 구분한다.
 */
export async function sendFile(db: D1Database, bucket: ReadableBucket, photoId: string, file: FileName, request: Headers) {
  const photo = await db
    .prepare(`SELECT ${KEY_COLUMNS[file]} AS key, mime FROM photos WHERE id = ?`)
    .bind(photoId)
    .first<{ key: string; mime: string }>();
  if (photo === null) throw new ApiError(404, "photo_not_found", { photo_ids: [photoId] });
  const missing = new ApiError(404, "file_not_found", { photo_id: photoId, file });

  // R2는 따옴표가 없는 값 같은 잘못된 ETag를 받으면 에러를 던진다. 그런 값은 없는 것으로 본다.
  const ifNoneMatch = request.get("if-none-match") ?? "";
  const onlyIf = new Headers(ETAGS.test(ifNoneMatch) ? { "if-none-match": ifNoneMatch } : {});
  const read = (range?: R2Range) => bucket.get(photo.key, { onlyIf, ...(range && { range }) });

  let range = parseRange(request.get("range"));
  let object: Awaited<ReturnType<typeof read>>;
  try {
    object = await read(range);
  } catch (error) {
    // 파일의 끝을 넘는 범위면 R2가 이 번호로 실패한다.
    if (range === undefined || !String(error).includes("(10039)")) throw error;
    const stored = await bucket.head(photo.key);
    if (stored === null) throw missing;
    return new Response(null, { status: 416, headers: { "content-range": `bytes */${stored.size}` } });
  }

  // 이어받으려는 파일이 지금 파일과 다르면 조각이 아니라 전체를 준다. 섞이면 깨진 파일이 된다.
  const ifRange = request.get("if-range");
  if (object !== null && range !== undefined && ifRange !== null && ifRange !== object.httpEtag) {
    range = undefined;
    object = await read();
  }
  if (object === null) throw missing;

  const headers = new Headers({
    etag: object.httpEtag,
    // 키가 내용 해시이고 덮어쓰지 않아서 한 번 받은 파일은 바뀌지 않는다.
    "cache-control": "private, max-age=31536000, immutable",
    "accept-ranges": "bytes",
  });
  if (!("body" in object) || object.body === undefined) return new Response(null, { status: 304, headers });

  headers.set("content-type", contentType(file, photo.mime));
  headers.set("x-content-type-options", "nosniff");
  if (range === undefined) {
    headers.set("content-length", String(object.size));
    return new Response(object.body, { headers });
  }
  const { start, length } = servedRange(range, object.size);
  headers.set("content-length", String(length));
  headers.set("content-range", `bytes ${start}-${start + length - 1}/${object.size}`);
  return new Response(object.body, { status: 206, headers });
}

/** mime은 앱이 보낸 글자 그대로라, 브라우저가 실행할 수 있는 형식으로는 주지 않는다. SVG도 스크립트를 담을 수 있다. */
function contentType(file: FileName, mime: string): string {
  if (file !== "original") return "image/jpeg";
  return /^(image|video)\/(?!svg)[\w.+-]+$/i.test(mime) ? mime : "application/octet-stream";
}

/** 범위 하나만 다룬다. 여러 범위나 모르는 모양이면 없는 것으로 보고 전체를 준다(RFC 9110 14.2). */
function parseRange(header: string | null): R2Range | undefined {
  const [, first, last] = /^bytes=(\d{0,15})-(\d{0,15})$/i.exec(header ?? "") ?? [];
  if (first === undefined || last === undefined || (first === "" && last === "")) return undefined;
  if (first === "") return { suffix: Number(last) };
  if (last === "") return { offset: Number(first) };
  if (Number(last) < Number(first)) return undefined;
  return { offset: Number(first), length: Number(last) - Number(first) + 1 };
}

function servedRange(range: R2Range, size: number): { start: number; length: number } {
  if ("suffix" in range) {
    const length = Math.min(range.suffix, size);
    return { start: size - length, length };
  }
  const start = range.offset ?? 0;
  return { start, length: Math.min(range.length ?? size, size - start) };
}
