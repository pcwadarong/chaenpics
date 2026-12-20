import { AwsClient } from "aws4fetch";
import { ApiError } from "./errors.ts";
import type { Env, ReadableBucket } from "./env.ts";

/** 와이파이를 기다리는 백그라운드 업로드가 하루 안에 이어질 수 있게 한다. 지나면 다시 발급받는다. */
const UPLOAD_URL_SECONDS = 24 * 60 * 60;

export type StorageKeys = { original: string; thumb_sm: string; thumb_lg: string };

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
 * R2의 원본이 폰의 원본과 같은지 확인한다. 앱은 사진 기록의 성공을 믿고 폰의 원본을 지울 수 있다.
 * 서명된 주소로 올린 파일에는 로컬 R2가 checksums.sha256을 남기지 않아, 늘 남기는 md5로 비교한다.
 */
export async function assertOriginalStored(bucket: ReadableBucket, key: string, phone: { bytes: number; md5: string }) {
  const original = await bucket.head(key);
  if (original === null) throw new ApiError(409, "upload_incomplete", { missing: ["original"] });
  const storedMd5 = original.checksums.md5 === undefined ? null : toHex(original.checksums.md5);
  if (original.size !== phone.bytes || storedMd5 !== phone.md5) {
    throw new ApiError(409, "original_mismatch", { stored_bytes: original.size, stored_md5: storedMd5 });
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

  const url = new URL(`${env.R2_S3_ENDPOINT}/${env.R2_BUCKET}/${key}`, requestUrl);
  url.searchParams.set("X-Amz-Expires", String(UPLOAD_URL_SECONDS));
  const client = new AwsClient({
    accessKeyId: env.R2_ACCESS_KEY_ID,
    secretAccessKey: env.R2_SECRET_ACCESS_KEY,
    service: "s3",
    region: "auto",
  });
  const signed = await client.sign(url, { method: "PUT", headers, aws: { signQuery: true, allHeaders: true } });
  return { method: "PUT", url: signed.url, headers };
}

function hexToBase64(hex: string): string {
  return btoa(String.fromCharCode(...hex.match(/../g)!.map((byte) => Number.parseInt(byte, 16))));
}

function toHex(buffer: ArrayBuffer): string {
  return Array.from(new Uint8Array(buffer), (byte) => byte.toString(16).padStart(2, "0")).join("");
}
