import { AwsClient } from "aws4fetch";
import { ApiError } from "./errors.ts";
import type { Env } from "./env.ts";

/** 와이파이를 기다리는 백그라운드 업로드가 하루 안에 이어질 수 있게 한다. 지나면 다시 발급받는다. */
const UPLOAD_URL_SECONDS = 24 * 60 * 60;

export type StorageKeys = { original: string; thumb_sm: string; thumb_lg: string };

/** 같은 형식을 다르게 적은 확장자. 맞추지 않으면 같은 원본이 이름만 다른 키에 두 벌 생긴다. */
const EXTENSION_ALIASES: Record<string, string> = { jpeg: "jpg", jpe: "jpg", tiff: "tif" };

/** 키는 내용 해시로만 정한다. 파일 이름에서는 확장자만 쓴다. */
export function storageKeys(sha256: string, fileName: string): StorageKeys {
  const extension = /\.([a-z0-9]{1,8})$/i.exec(fileName)?.[1]?.toLowerCase();
  if (extension === undefined) throw new ApiError(400, "file_extension_required");
  return {
    original: `originals/${sha256}.${EXTENSION_ALIASES[extension] ?? extension}`,
    thumb_sm: `thumbs/sm/${sha256}.jpg`,
    thumb_lg: `thumbs/lg/${sha256}.jpg`,
  };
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
