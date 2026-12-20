import { describe, expect, it } from "vitest";
import app from "../src/index.ts";
import { PAGE_SIZE } from "../src/page.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { readAll } = server;

const sql = async (text: string) => (await server.env()).DB.prepare(text).run();
/** id가 만든 순서와 반대라서, id 순서로 나누면 새 사진을 놓친다. */
const insertPhotos = (from: number, to: number, folder = "folder-keep", deletedAt = "NULL") =>
  sql(`WITH RECURSIVE n(i) AS (SELECT ${from} UNION ALL SELECT i + 1 FROM n WHERE i < ${to})
    INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
      favorite, taken_at_original, tz_offset, source, file_name, imported_at, deleted_at)
    SELECT printf('a-%05d', 99999 - i), '${folder}', 'h-' || i, 'o/' || i, 's/' || i, 'l/' || i, mime, bytes, width,
      height, kind, favorite, taken_at_original, tz_offset, source, file_name, imported_at, ${deletedAt}
    FROM n, photos p WHERE p.id = 'photo-01'`);

const ids = (pages: Json[][]) => pages.flat().map(({ id }) => id as string);
const storedIds = async (where: string) =>
  (await (await server.env()).DB.prepare(`SELECT id FROM photos WHERE ${where}`).all<{ id: string }>()).results.map(({ id }) => id);

describe("나눠 받기", () => {
  it.each([
    ["/photos", "deleted_at IS NULL"],
    ["/folders/folder-keep/photos", "deleted_at IS NULL AND folder_id = 'folder-keep'"],
    ["/photos/trash", "deleted_at IS NOT NULL"],
  ])("%s가 한 장을 넘을 때, 끝까지 받으면 모든 사진이 한 번씩 있어야 한다", async (path, where) => {
    await insertPhotos(1, 2_100);
    // 한꺼번에 버린 사진은 시각이 모두 같다.
    await insertPhotos(3_001, 5_100, "folder-keep", "'2026-12-01T00:00:00Z'");
    const { pages } = await readAll(path);

    expect(pages.map((page) => page.length)).toEqual([PAGE_SIZE, PAGE_SIZE, expect.any(Number)]);
    expect(ids(pages).toSorted()).toEqual((await storedIds(where)).toSorted());
  });

  it.each([
    [0, null],
    [1, expect.any(String)],
  ])("사진이 한 장 분량보다 %s장 많을 때, 다음이 있는지는 실제로 남은 사진이 있는지와 같아야 한다", async (extra, next) => {
    await insertPhotos(1, PAGE_SIZE - 60 + extra);
    const { body } = await server.request("GET", "/photos");

    expect([body.items.length, body.next_cursor]).toEqual([PAGE_SIZE, next]);
  });

  it.each(["/photos", "/folders/folder-keep/photos", "/photos/trash"])(
    "%s를 끝까지 받을 때, D1이 읽는 행은 사진 수에 비례해야 한다",
    async (path) => {
      await insertPhotos(1, 3_000);
      await insertPhotos(3_001, 6_000, "folder-inbox", "'2026-12-01T00:00:00Z'");
      const { DB } = await server.env();
      let rowsRead = 0;
      const counting = {
        prepare: (text: string) => DB.prepare(text),
        batch: async (statements: D1PreparedStatement[]) => {
          const results = await DB.batch(statements);
          for (const { meta } of results) rowsRead += meta.rows_read;
          return results;
        },
      };
      let cursor: string | null = null;
      do {
        const query: string = cursor === null ? "" : `?cursor=${cursor}`;
        const response = await app.fetch(new Request(`http://localhost${path}${query}`), { DB: counting });
        ({ next_cursor: cursor } = (await response.json()) as Json as { next_cursor: string | null });
      } while (cursor !== null);

      // 휴지통 사진 3,000장을 지나가는 것까지 한 번씩이다. 장마다 처음부터 훑으면 10,000행을 넘는다.
      expect(rowsRead).toBeGreaterThan(3_000);
      expect(rowsRead).toBeLessThan(6_200);
    },
  );

  it("휴지통을 나눠 받을 때도, 최근에 버린 사진부터 나와야 한다", async () => {
    await insertPhotos(1, 900, "folder-inbox", "'2026-12-10T00:00:00Z'");
    await insertPhotos(901, 1_800, "folder-inbox", "'2026-12-01T00:00:00Z'");
    const times = (await readAll("/photos/trash")).pages.flat().map(({ deleted_at }) => deleted_at);

    expect(times).toHaveLength(1_800);
    expect(times).toEqual(times.toSorted().toReversed());
  });

  it("받는 중에 새 사진이 들어왔을 때, 멈추지 않고 새 사진까지 한 번씩 주어야 한다", async () => {
    await insertPhotos(1, 2_100);
    const { status, pages } = await readAll("/photos", (page) => insertPhotos(5_000 + page, 5_000 + page));

    expect(status).toBe(200);
    expect(ids(pages)).toEqual(expect.arrayContaining(["a-94998", "a-94997"]));
    expect(ids(pages).toSorted()).toEqual((await storedIds("TRUE")).toSorted());
  });

  const change = async (method: string, path: string, body: unknown) => {
    const response = await server.request(method, path, body);
    expect(response.status).toBe(200);
    return response.body;
  };
  const trash = (id: string) => change("POST", "/photos/trash", { photo_ids: [id] });
  it.each<[string, () => Promise<() => Promise<unknown>>]>([
    ["수정", async () => () => change("PATCH", "/photos", { photos: [{ id: "photo-01", set: { favorite: true } }] })],
    ["휴지통에 넣기", async () => () => trash("photo-01")],
    [
      "복구",
      async () => {
        await trash("photo-01");
        return () => change("POST", "/photos/restore", { photo_ids: ["photo-01"] });
      },
    ],
    [
      "되돌리기",
      async () => {
        const { change_id } = await trash("photo-01");
        return () => change("POST", `/changes/${change_id}/undo`, {});
      },
    ],
    [
      "완전히 지우기",
      async () => {
        const { photos } = await trash("photo-01");
        const { BUCKET } = await server.env();
        await BUCKET.put(photos[0].r2_key, "원본");
        const seen = [{ id: "photo-01", deleted_at: photos[0].deleted_at }];
        return async () => {
          const { purged_photo_ids } = await change("POST", "/photos/purge", { photos: seen, confirmed_count: 1 });
          expect(purged_photo_ids).toEqual(["photo-01"]);
        };
      },
    ],
  ])("받는 중에 사진이 바뀌었을 때(%s), 이어서 주지 않고 처음부터 다시 받게 알려야 한다", async (_, prepare) => {
    await insertPhotos(1, 1_100);
    const act = await prepare();

    expect(await readAll("/photos", act)).toMatchObject({ status: 409, error: "list_changed" });
    expect((await readAll("/photos")).status).toBe(200);
  });

  it("받는 중에 이미 준 행이 없어졌을 때도, 뒤의 행이 밀려 빠지지 않아야 한다", async () => {
    await insertPhotos(1, 5_100);
    await sql("INSERT INTO photo_tags SELECT id, 'tag-mom' FROM photos WHERE id LIKE 'a-%'");
    const { pages } = await readAll("/photo-tags", () =>
      sql("DELETE FROM photo_tags WHERE rowid IN (SELECT rowid FROM photo_tags ORDER BY rowid LIMIT 50)"),
    );

    expect(pages.map((page) => page.length)).toEqual([5_000, 69 + 100]);
    expect(new Set(pages.flat().map((row) => JSON.stringify(row))).size).toBe(69 + 5_100);
  });

  it.each(["", "1000", "1.0.0", "a.b.c-1", "1.0.0-1;", "0.0.0-99999999999999999999"])(
    "서버가 주지 않은 cursor(%j)일 때, 처음부터 주지 않고 400으로 알려야 한다",
    async (cursor) => {
      expect(await server.request("GET", `/photos?${new URLSearchParams({ cursor })}`)).toEqual({ status: 400, body: { error: "invalid_cursor" } });
    },
  );
});
