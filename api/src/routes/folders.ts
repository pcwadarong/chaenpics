import { Hono } from "hono";
import { z } from "zod";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { mapPage, readPage } from "../page.ts";
import { assertFoldersExist, readPhotoPage, toPhoto } from "../photo.ts";
import { nowUtc, parseBody } from "../validate.ts";

type FolderRow = { offline_pinned: 0 | 1; [column: string]: string | number | null };

const toFolder = (row: FolderRow) => ({ ...row, offline_pinned: row.offline_pinned === 1 });

/** 새로 가져온 사진이 들어오는 폴더. 첫 마이그레이션이 만든다. 이름은 바뀔 수 있어서 id로 정해 둔다. */
const INBOX_FOLDER_ID = "folder-inbox";

/** 저장할 이름의 길이. 유니코드 코드 포인트로 센다(Swift의 `unicodeScalars.count`). */
const MAX_NAME_LENGTH = 100;

/**
 * 맞추기 전 이름의 길이(UTF-16). 아래 정규식은 가운데 공백이 길면 길이의 제곱만큼 걸려서 먼저 막는다.
 * 자모가 풀린 한글은 세 배까지 길어지므로 저장할 길이보다 넉넉히 둔다.
 */
const MAX_RAW_NAME_LENGTH = 1_000;

/**
 * iOS의 `.whitespacesAndNewlines`와 같은 글자. JS의 `trim()`은 U+0085와 U+200B를 남기고 U+FEFF를 지워서,
 * 그대로 쓰면 앱과 서버가 같은 이름을 다르게 본다.
 */
const BLANK = "[\\t-\\r \\x85\\xa0\\u1680\\u2000-\\u200b\\u2028\\u2029\\u202f\\u205f\\u3000]+";
const EDGE_BLANKS = new RegExp(`^${BLANK}|${BLANK}$`, "g");

/** iOS의 `Folder.normalizedName(_:)`과 같은 규칙이다. */
const normalizedName = (name: string) => name.replace(EDGE_BLANKS, "").normalize("NFC");

const newFolder = z.strictObject({ name: z.string(), parent_id: z.string().min(1).nullable() });

export const folders = new Hono<AppEnv>()
  .get("/", async (c) => {
    const page = await readPage<FolderRow>(c.env.DB, c.req.query("cursor"), { from: "folders" });
    return c.json(mapPage(page, toFolder));
  })
  .get("/inbox", async (c) => {
    await assertFoldersExist(c.env.DB, [INBOX_FOLDER_ID]);
    return c.json({ id: INBOX_FOLDER_ID });
  })
  /** 같은 위치의 맨 뒤에 만든다. 이름이 겹치는지는 DB의 유니크 인덱스가 정해서, 동시에 만들어도 하나만 생긴다. */
  .post("/", async (c) => {
    const { name: rawName, parent_id } = await parseBody(c.req.raw, newFolder);
    const tooLong = new ApiError(400, "folder_name_too_long", { max_length: MAX_NAME_LENGTH });
    if (rawName.length > MAX_RAW_NAME_LENGTH) throw tooLong;
    if (parent_id !== null) await assertFoldersExist(c.env.DB, [parent_id]);
    const name = normalizedName(rawName);
    if (name === "") throw new ApiError(400, "folder_name_empty");
    if ([...name].length > MAX_NAME_LENGTH) throw tooLong;

    const created = await c.env.DB.prepare(
      `INSERT INTO folders (id, parent_id, name, sort_order, offline_pinned, updated_at)
       SELECT ?1, ?2, ?3, ifnull(max(sort_order), -1) + 1, 0, ?4 FROM folders WHERE parent_id IS ?2
       ON CONFLICT DO NOTHING RETURNING *`,
    )
      .bind(crypto.randomUUID(), parent_id, name, nowUtc())
      .first<FolderRow>();
    if (created === null) throw new ApiError(409, "folder_name_taken");
    return c.json(toFolder(created), 201);
  })
  /** 이 폴더에 바로 든 사진만 준다. 하위 폴더와 휴지통은 뺀다. 빈 폴더는 빈 목록, 없는 폴더는 404다. */
  .get("/:id/photos", async (c) => {
    const folderId = c.req.param("id");
    await assertFoldersExist(c.env.DB, [folderId]);
    const page = await readPhotoPage(c.env.DB, c.req.query("cursor"), {
      name: `folder:${folderId}`,
      where: "folder_id = ?2 AND deleted_at IS NULL",
      params: [folderId],
    });
    return c.json(mapPage(page, toPhoto));
  });
