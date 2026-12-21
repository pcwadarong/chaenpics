import { Hono } from "hono";
import { ApiError } from "../errors.ts";
import { assertNotPurging, contentHash, fileIdentity, toPhoto, type PhotoRow } from "../photo.ts";
import type { AppEnv } from "../env.ts";
import { findStorageKeys, liveVideoKey, signUpload } from "../storage.ts";
import { parseBody } from "../validate.ts";

const uploadBody = fileIdentity.extend({ live_video_sha256: contentHash.optional() });

export const uploads = new Hono<AppEnv>()
  /**
   * 이미 기록된 사진이면 그 사진을 준다. 휴지통에 있을 수 있으니 앱이 `deleted_at`을 봐야 한다.
   * 아니면 아직 없는 파일의 주소만 준다. 올리다 만 업로드는 남은 것만 이어서 올리면 된다.
   * 라이브 포토는 영상의 해시를 함께 보내고, 영상의 주소는 `live_video`로 받는다.
   * 기록된 라이브 포토라도 영상이 R2에 없으면 그 주소를 준다. 기록 중에 같은 영상을 쓰는 사진의 비우기가 끝나면 생긴다.
   */
  .post("/", async (c) => {
    const { sha256, file_name, live_video_sha256 } = await parseBody(c.req.raw, uploadBody);
    const videoKey = live_video_sha256 === undefined ? undefined : liveVideoKey(live_video_sha256);
    const existing = await c.env.DB.prepare("SELECT * FROM photos WHERE sha256 = ?").bind(sha256).first<PhotoRow>();
    if (existing !== null) assertNotPurging(existing);
    if (videoKey !== undefined) await assertVideoNotPurging(c.env.DB, videoKey);

    const uploadFor = async (key: string, checksum?: string) =>
      (await c.env.BUCKET.head(key)) === null ? signUpload(c.env, c.req.url, key, checksum) : null;
    if (existing !== null) {
      const missingVideo = videoKey !== undefined && existing.live_video_key === videoKey
        ? await uploadFor(videoKey, live_video_sha256)
        : null;
      if (missingVideo === null) return c.json({ status: "exists", photo: toPhoto(existing) });
      return c.json({ status: "upload", uploads: { original: null, thumb_sm: null, thumb_lg: null, live_video: missingVideo } });
    }

    const keys = await findStorageKeys(c.env.BUCKET, sha256, file_name);
    const [original, thumb_sm, thumb_lg, live_video] = await Promise.all([
      uploadFor(keys.original, sha256),
      uploadFor(keys.thumb_sm),
      uploadFor(keys.thumb_lg),
      videoKey === undefined ? undefined : uploadFor(videoKey, live_video_sha256),
    ]);
    return c.json({ status: "upload", uploads: { original, thumb_sm, thumb_lg, live_video } });
  });

/**
 * 같은 영상을 쓰는 사진을 휴지통 비우기가 맡았으면, 그 실행이 영상을 지울 수 있다.
 * 그 사이에 다시 올리면 새 영상이 버킷 잠금(30일)에 걸려 그 실행이 끝나지 못하고, 이 사진도 그동안 기록되지 못한다.
 */
async function assertVideoNotPurging(db: D1Database, key: string): Promise<void> {
  const purging = await db
    .prepare("SELECT 1 FROM photos WHERE live_video_key = ? AND purge_run_id IS NOT NULL LIMIT 1")
    .bind(key)
    .first();
  if (purging !== null) throw new ApiError(409, "live_video_purging");
}
