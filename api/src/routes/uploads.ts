import { Hono } from "hono";
import { z } from "zod";
import { assertNotPurging, assertSharedFilesNotPurging, contentHash, fileIdentity, toPhoto, type PhotoRow } from "../photo.ts";
import type { AppEnv } from "../env.ts";
import { findRawKey, findStorageKeys, liveVideoKey, signUpload } from "../storage.ts";
import { parseBody } from "../validate.ts";

const uploadBody = fileIdentity
  .extend({
    live_video_sha256: contentHash.optional(),
    raw_sha256: contentHash.optional(),
    raw_file_name: z.string().min(1).optional(),
  })
  .refine(
    ({ raw_sha256, raw_file_name }) => (raw_sha256 === undefined) === (raw_file_name === undefined),
    "raw_sha256과 raw_file_name은 함께 있거나 함께 없어야 한다",
  );

export const uploads = new Hono<AppEnv>()
  /**
   * 이미 기록된 사진이면 그 사진을 준다. 휴지통에 있을 수 있으니 앱이 `deleted_at`을 봐야 한다.
   * 아니면 아직 없는 파일의 주소만 준다. 올리다 만 업로드는 남은 것만 이어서 올리면 된다.
   * 라이브 포토는 영상의 해시를, RAW와 함께 찍은 사진은 RAW의 해시와 파일 이름을 함께 보내고, 그 주소는 `live_video`, `raw`로 받는다.
   * 기록된 사진이라도 영상이나 RAW가 R2에 없으면 그 주소를 준다. 기록 중에 같은 파일을 쓰는 사진의 비우기가 끝나면 생긴다.
   */
  .post("/", async (c) => {
    const { sha256, file_name, live_video_sha256, raw_sha256, raw_file_name } = await parseBody(c.req.raw, uploadBody);
    const videoKey = live_video_sha256 === undefined ? undefined : liveVideoKey(live_video_sha256);
    const existing = await c.env.DB.prepare("SELECT * FROM photos WHERE sha256 = ?").bind(sha256).first<PhotoRow>();
    if (existing !== null) assertNotPurging(existing);
    // 기록된 사진의 RAW는 기록된 키를 쓴다. R2에 RAW가 없으면 받은 이름의 확장자로 정한 키는 기록된 키와 다를 수 있다.
    const recordedRawKey = raw_sha256 !== undefined && existing?.raw_key?.startsWith(`raw/${raw_sha256}.`) ? existing.raw_key : undefined;
    const rawKey = raw_sha256 === undefined ? undefined : recordedRawKey ?? (await findRawKey(c.env.BUCKET, raw_sha256, raw_file_name!));
    await assertSharedFilesNotPurging(c.env.DB, { live_video: videoKey, raw: rawKey });

    const uploadFor = async (key: string, checksum?: string) =>
      (await c.env.BUCKET.head(key)) === null ? signUpload(c.env, c.req.url, key, checksum) : null;
    if (existing !== null) {
      const [missingVideo, missingRaw] = await Promise.all([
        videoKey !== undefined && existing.live_video_key === videoKey ? uploadFor(videoKey, live_video_sha256) : null,
        recordedRawKey === undefined ? null : uploadFor(recordedRawKey, raw_sha256),
      ]);
      if (missingVideo === null && missingRaw === null) return c.json({ status: "exists", photo: toPhoto(existing) });
      return c.json({
        status: "upload",
        uploads: {
          original: null,
          thumb_sm: null,
          thumb_lg: null,
          ...(videoKey === undefined ? {} : { live_video: missingVideo }),
          ...(rawKey === undefined ? {} : { raw: missingRaw }),
        },
      });
    }

    const keys = await findStorageKeys(c.env.BUCKET, sha256, file_name);
    const [original, thumb_sm, thumb_lg, live_video, raw] = await Promise.all([
      uploadFor(keys.original, sha256),
      uploadFor(keys.thumb_sm),
      uploadFor(keys.thumb_lg),
      videoKey === undefined ? undefined : uploadFor(videoKey, live_video_sha256),
      rawKey === undefined ? undefined : uploadFor(rawKey, raw_sha256),
    ]);
    return c.json({ status: "upload", uploads: { original, thumb_sm, thumb_lg, live_video, raw } });
  });
