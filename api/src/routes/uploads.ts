import { Hono } from "hono";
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
   */
  .post("/", async (c) => {
    const { sha256, file_name, live_video_sha256 } = await parseBody(c.req.raw, uploadBody);
    const existing = await c.env.DB.prepare("SELECT * FROM photos WHERE sha256 = ?").bind(sha256).first<PhotoRow>();
    if (existing !== null) {
      assertNotPurging(existing);
      return c.json({ status: "exists", photo: toPhoto(existing) });
    }

    const keys = await findStorageKeys(c.env.BUCKET, sha256, file_name);
    const uploadFor = async (key: string, checksum?: string) =>
      (await c.env.BUCKET.head(key)) === null ? signUpload(c.env, c.req.url, key, checksum) : null;
    const [original, thumb_sm, thumb_lg, live_video] = await Promise.all([
      uploadFor(keys.original, sha256),
      uploadFor(keys.thumb_sm),
      uploadFor(keys.thumb_lg),
      live_video_sha256 === undefined ? undefined : uploadFor(liveVideoKey(live_video_sha256), live_video_sha256),
    ]);
    return c.json({ status: "upload", uploads: { original, thumb_sm, thumb_lg, live_video } });
  });
