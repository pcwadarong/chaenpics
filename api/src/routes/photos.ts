import { Hono } from "hono";
import { z } from "zod";
import { changePhotos } from "../changes.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { assertFoldersExist, findPhotos, newPhoto, photoEdits, toColumns, toPhoto, type PhotoRow } from "../photo.ts";
import { storageKeys } from "../storage.ts";
import { nowUtc, parseBody } from "../validate.ts";

/** 목록을 D1에 문자열 하나로 넘긴다. 사진마다 붙는 값까지 더해도 D1의 문자열 제한(2,000,000바이트)보다 작다. */
const MAX_PHOTOS = 10_000;

const unique = (ids: string[]) => new Set(ids).size === ids.length;

const toHex = (buffer: ArrayBuffer) =>
  Array.from(new Uint8Array(buffer), (byte) => byte.toString(16).padStart(2, "0")).join("");

const editBody = z.strictObject({
  photos: z
    .array(
      z.strictObject({
        id: z.string(),
        set: photoEdits.refine((edits) => Object.keys(edits).length > 0, "바꿀 값이 없다"),
      }),
    )
    .min(1)
    .max(MAX_PHOTOS)
    .refine((photos) => unique(photos.map(({ id }) => id)), "같은 사진이 두 번 들어 있다"),
  confirmed_count: z.int().optional(),
});

const trashBody = z.strictObject({
  photo_ids: z.array(z.string()).min(1).max(MAX_PHOTOS).refine(unique, "같은 사진이 두 번 들어 있다"),
  confirmed_count: z.int().optional(),
});

export const photos = new Hono<AppEnv>()
  /** 휴지통에 있는 사진도 준다. */
  .get("/:id", async (c) => {
    const [row] = await findPhotos(c.env.DB, [c.req.param("id")]);
    return c.json(toPhoto(row!));
  })
  /** 업로드가 끝난 사진을 기록한다. 같은 내용이 이미 있으면 새로 만들지 않고 있던 사진을 준다. */
  .post("/", async (c) => {
    const { md5, ...body } = await parseBody(c.req.raw, newPhoto);
    await assertFoldersExist(c.env.DB, [body.folder_id]);

    const findExisting = () =>
      c.env.DB.prepare("SELECT * FROM photos WHERE sha256 = ?").bind(body.sha256).first<PhotoRow>();
    const existing = await findExisting();
    if (existing !== null) return c.json(toPhoto(existing));

    // 파일이 없는데 기록하면 앱이 올라간 줄 알고 사진 앱에서 원본을 지울 수 있다.
    const keys = storageKeys(body.sha256, body.file_name);
    const objects = await Promise.all(
      Object.entries(keys).map(async ([name, key]) => ({ name, object: await c.env.BUCKET.head(key) })),
    );
    const missing = objects.filter(({ object }) => object === null).map(({ name }) => name);
    if (missing.length > 0) throw new ApiError(409, "upload_incomplete", { missing });
    // 앱은 이 응답을 믿고 폰의 원본을 지울 수 있다. 크기만 같은 깨진 파일을 성공으로 답하지 않는다.
    // 서명된 주소로 올린 파일에는 checksums.sha256이 남지 않아, R2가 늘 남기는 md5로 비교한다.
    const original = objects.find(({ name }) => name === "original")!.object!;
    const storedMd5 = original.checksums.md5 === undefined ? null : toHex(original.checksums.md5);
    if (original.size !== body.bytes || storedMd5 !== md5) {
      throw new ApiError(409, "original_mismatch", { stored_bytes: original.size, stored_md5: storedMd5 });
    }

    const columns = toColumns({
      id: crypto.randomUUID(),
      ...body,
      r2_key: keys.original,
      thumb_sm_key: keys.thumb_sm,
      thumb_lg_key: keys.thumb_lg,
      imported_at: nowUtc(),
      deleted_at: null,
    });
    const names = Object.keys(columns);
    const inserted = await c.env.DB.prepare(
      `INSERT INTO photos (${names.join(", ")}) VALUES (${names.map(() => "?").join(", ")})
       ON CONFLICT (sha256) DO NOTHING RETURNING *`,
    )
      .bind(...Object.values(columns))
      .first<PhotoRow>();
    if (inserted !== null) return c.json(toPhoto(inserted), 201);
    // 같은 파일의 기록 요청이 동시에 와서 다른 쪽이 먼저 들어갔다.
    return c.json(toPhoto((await findExisting())!));
  })
  .patch("/", async (c) => {
    const body = await parseBody(c.req.raw, editBody);
    await assertFoldersExist(
      c.env.DB,
      body.photos.flatMap(({ set }) => set.folder_id ?? []),
    );
    const targets = body.photos.map(({ id, set }) => ({ id, after: toColumns(set) }));
    return c.json(await changePhotos(c.env.DB, "edit", targets, body.confirmed_count));
  })
  .post("/trash", async (c) => {
    const body = await parseBody(c.req.raw, trashBody);
    const deleted_at = nowUtc();
    const targets = body.photo_ids.map((id) => ({ id, after: { deleted_at } }));
    return c.json(await changePhotos(c.env.DB, "trash", targets, body.confirmed_count));
  })
  .post("/restore", async (c) => {
    const body = await parseBody(c.req.raw, trashBody);
    const targets = body.photo_ids.map((id) => ({ id, after: { deleted_at: null } }));
    return c.json(await changePhotos(c.env.DB, "restore", targets, body.confirmed_count));
  });
