import { AwsClient } from "aws4fetch";
import { ApiError } from "./errors.ts";
import type { Env, ReadableBucket } from "./env.ts";

/** 와이파이를 기다리는 백그라운드 업로드가 하루 안에 이어질 수 있게 한다. 지나면 다시 발급받는다. */
const UPLOAD_URL_SECONDS = 24 * 60 * 60;

/**
 * 앱은 주소를 받자마자 쓴다. R2는 요청이 시작될 때만 만료를 봐서 받는 중에는 끊기지 않는다.
 * 동영상의 다음 부분을 받을 때는 이 Worker의 주소부터 다시 요청한다.
 */
const DOWNLOAD_URL_SECONDS = 5 * 60;

/**
 * 버킷의 맨 위 폴더는 originals/, live/, thumbs/ 셋이다. 맥의 백업(scripts/backup.sh)이 폴더마다 따로 받으니,
 * 새 폴더를 만들면 거기에도 더한다. test/backupScript.test.ts가 이 파일의 키와 스크립트의 목록을 맞춰 본다.
 * 썸네일의 키는 원본의 해시라, 같은 원본을 다시 올리면 바이트가 다른 썸네일이 같은 키에 들어갈 수 있다.
 * 이 밖에 환경 이름 파일(env.ts의 `ENVIRONMENT_KEY`) 하나가 있다. 사진이 아니라 백업은 받지 않는다.
 * 올릴 주소는 아래처럼 내용 해시로 만든 키에만 서명하므로 그 파일에는 서명된 주소가 생기지 않는다.
 */
export type StorageKeys = { original: string; thumb_sm: string; thumb_lg: string };

/**
 * 라이브 포토의 영상 키. 영상의 내용 해시로 정한다. 사진 앱이 주는 라이브 포토의 영상은 늘 QuickTime이라 확장자를 받지 않는다.
 * 원본과 경로를 나눠서, 같은 내용을 동영상 사진으로 따로 올려도 그 원본의 키를 함께 쓰지 않는다.
 */
export const liveVideoKey = (sha256: string) => `live/${sha256}.mov`;

/**
 * 키는 내용 해시로만 정하고, 파일 이름에서는 확장자만 쓴다.
 * 같은 내용이 다른 확장자로 이미 올라와 있으면 그 키를 쓴다. 원본이 두 벌 생기지 않는다.
 * 확장자가 다른 두 주소를 원본이 올라오기 전에 모두 발급받으면 막지 못한다.
 */
export async function findStorageKeys(bucket: ReadableBucket, sha256: string, fileName: string): Promise<StorageKeys> {
  const extension = /\.([a-z0-9]{1,8})$/i.exec(fileName)?.[1]?.toLowerCase();
  if (extension === undefined) throw new ApiError(400, "file_extension_required");
  const { objects } = await bucket.list({ prefix: `originals/${sha256}.`, limit: 1 });
  return {
    original: objects[0]?.key ?? `originals/${sha256}.${extension}`,
    thumb_sm: `thumbs/sm/${sha256}.jpg`,
    thumb_lg: `thumbs/lg/${sha256}.jpg`,
  };
}

/**
 * R2의 파일이 폰의 파일과 같은지 확인한다. 앱은 사진 기록의 성공을 믿고 폰의 원본을 지울 수 있다.
 * 서명된 주소로 올린 파일에는 로컬 R2가 checksums.sha256을 남기지 않아, 늘 남기는 md5로 비교한다.
 * 라이브 포토의 영상도 원본처럼 확인한다. 폰에서 라이브 포토를 지우면 영상도 함께 없어진다.
 */
export async function assertStored(
  bucket: ReadableBucket,
  file: "original" | "live_video",
  key: string,
  phone: { bytes: number; md5: string },
) {
  const stored = await bucket.head(key);
  if (stored === null) throw new ApiError(409, "upload_incomplete", { missing: [file] });
  const storedMd5 = stored.checksums.md5 === undefined ? null : toHex(stored.checksums.md5);
  if (stored.size !== phone.bytes || storedMd5 !== phone.md5) {
    throw new ApiError(409, `${file}_mismatch`, { stored_bytes: stored.size, stored_md5: storedMd5 });
  }
}

/**
 * 앱이 R2에 직접 올릴 주소. 헤더도 서명에 들어가서, 앱이 `headers`를 그대로 보내지 않으면 거절된다.
 * - `if-none-match: *`: 같은 키가 이미 있으면 R2가 412로 거절한다. 덮어쓸 수 없다.
 * - `x-amz-checksum-sha256`: 받은 바이트의 해시가 키와 다르면 R2가 저장하지 않는다.
 */
export async function signUpload(env: Env, requestUrl: string, key: string, sha256?: string) {
  const headers: Record<string, string> = { "if-none-match": "*" };
  if (sha256 !== undefined) headers["x-amz-checksum-sha256"] = hexToBase64(sha256);

  const url = await presign(env, requestUrl, key, { method: "PUT", seconds: UPLOAD_URL_SECONDS, headers });
  return { method: "PUT", url, headers };
}

/**
 * 앱이 R2에서 직접 받을 주소. 이 키를 GET으로 받는 데만 쓸 수 있고, 형식을 바꿔도 서명이 맞지 않는다.
 * 로컬 R2는 `response-content-type`을 따르지 않고 늘 `application/octet-stream`으로 준다(README "파일 내려받기").
 */
export const signDownload = (env: Env, requestUrl: string, key: string, contentType: string) =>
  presign(env, requestUrl, key, {
    method: "GET",
    seconds: DOWNLOAD_URL_SECONDS,
    query: { "response-content-type": contentType },
  });

type Presign = {
  method: "GET" | "PUT";
  seconds: number;
  headers?: Record<string, string>;
  query?: Record<string, string>;
};

/** 메서드, 키, 만료 시각, `headers`, `query`가 모두 서명에 들어간다. 주소 자체가 열쇠라서 로그에 남기지 않는다. */
async function presign(env: Env, requestUrl: string, key: string, { method, seconds, headers, query }: Presign) {
  const url = new URL(`${env.R2_S3_ENDPOINT}/${env.R2_BUCKET}/${key}`, requestUrl);
  for (const [name, value] of Object.entries(query ?? {})) url.searchParams.set(name, value);
  url.searchParams.set("X-Amz-Expires", String(seconds));
  const client = new AwsClient({
    accessKeyId: env.R2_ACCESS_KEY_ID,
    secretAccessKey: env.R2_SECRET_ACCESS_KEY,
    service: "s3",
    region: "auto",
  });
  return (await client.sign(url, { method, headers, aws: { signQuery: true, allHeaders: true } })).url;
}

function hexToBase64(hex: string): string {
  return btoa(String.fromCharCode(...hex.match(/../g)!.map((byte) => Number.parseInt(byte, 16))));
}

function toHex(buffer: ArrayBuffer): string {
  return Array.from(new Uint8Array(buffer), (byte) => byte.toString(16).padStart(2, "0")).join("");
}
