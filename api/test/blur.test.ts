import { beforeEach, describe, expect, it } from "vitest";
import app from "../src/index.ts";
import { PAGE_SIZE } from "../src/page.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const send = (photos: Json[]) => request("POST", "/photos/blur", { photos });
const revision = async () => (await request("GET", "/tags")).body.revision;
const sql = async (text: string) => (await server.env()).DB.prepare(text).run();
const scores = async () =>
  Object.fromEntries(
    (await server.readAll("/photos")).pages.flat().map(({ id, blur_score }: Json) => [id, blur_score]),
  );
const stored = async (id: string) =>
  (await (await server.env()).DB.prepare("SELECT blur_score FROM photos WHERE id = ?").bind(id).first<Json>())!.blur_score;
const changeRows = async () =>
  (await (await server.env()).DB.prepare("SELECT count(*) AS n FROM photo_changes").first<Json>())!.n;

describe("흐림 점수", () => {
  // 시드(앱의 library.json)에는 목데이터 화면용 점수가 들어 있다. 여기서는 아직 아무것도 재지 않은 서버에서 시작한다.
  beforeEach(() => sql("UPDATE photos SET blur_score = NULL"));

  it("점수를 보냈을 때, 사진 목록에 실리고 재지 않은 사진은 null이어야 한다", async () => {
    expect(await send([{ id: "photo-01", blur_score: 12.5 }, { id: "photo-02", blur_score: 0 }])).toEqual({
      status: 200,
      body: { photos: expect.arrayContaining([{ id: "photo-01", blur_score: 12.5 }, { id: "photo-02", blur_score: 0 }]) },
    });

    const listed = await scores();
    expect(listed["photo-01"]).toBe(12.5);
    expect(listed["photo-02"]).toBe(0);
    expect(listed["photo-03"]).toBeNull();
    expect((await request("GET", "/photos/photo-01")).body.blur_score).toBe(12.5);
  });

  it("다시 쟀을 때, 새 값으로 덮어써야 한다. 재는 방법이 바뀌면 앱이 다시 보낸다", async () => {
    await send([{ id: "photo-01", blur_score: 12.5 }]);
    expect((await send([{ id: "photo-01", blur_score: 3 }])).status).toBe(200);
    expect(await stored("photo-01")).toBe(3);
  });

  it("같은 값을 다시 보냈을 때, 쓰지 않고 답에는 보낸 사진을 모두 지금 값으로 줘야 한다. 다시 보내도 하루 쓰기 한도를 쓰지 않는다", async () => {
    await send([{ id: "photo-01", blur_score: 12.5 }]);
    const { DB } = await server.env();
    let rowsWritten = 0;
    const counting = {
      prepare: (text: string) => DB.prepare(text),
      batch: async (statements: D1PreparedStatement[]) => {
        const results = await DB.batch(statements);
        for (const { meta } of results) rowsWritten += meta.rows_written;
        return results;
      },
    };
    const body = JSON.stringify({ photos: [{ id: "photo-01", blur_score: 12.5 }, { id: "photo-02", blur_score: 4 }] });
    const response = await app.fetch(
      new Request("http://localhost/photos/blur", { method: "POST", headers: { "content-type": "application/json" }, body }),
      { DB: counting, LOCAL_DEV: "1" },
    );

    expect(await response.json()).toEqual({
      photos: expect.arrayContaining([{ id: "photo-01", blur_score: 12.5 }, { id: "photo-02", blur_score: 4 }]),
    });
    // photo-02만 쓴다(줄 하나).
    expect(rowsWritten).toBe(1);
  });

  it("점수를 써도 변경 기록과 revision이 그대로여야 한다. 되돌리기 목록이 분석 기록으로 덮이지 않게 한다", async () => {
    const before = await revision();
    const rows = await changeRows();

    await send([{ id: "photo-01", blur_score: 1 }]);

    expect(await changeRows()).toBe(rows);
    expect(await revision()).toBe(before);
  });

  it("사진 정보를 고친 뒤 되돌려도, 그사이에 잰 점수는 남아야 한다", async () => {
    const edited = await request("PATCH", "/photos", { photos: [{ id: "photo-01", set: { favorite: true } }] });
    expect(edited.status).toBe(200);
    await send([{ id: "photo-01", blur_score: 7 }]);

    expect((await request("POST", `/changes/${edited.body.change_id}/undo`, {})).status).toBe(200);

    expect(await stored("photo-01")).toBe(7);
  });

  it("목록을 받는 도중에 점수를 써도, 처음부터 다시 받지 않고 끝까지 받아야 한다", async () => {
    // 한 장을 넘게 사진을 채운다. 장 사이에 쓴 것이 revision을 바꾸면 409가 난다.
    await sql(`WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ${PAGE_SIZE})
      INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
        favorite, taken_at_original, tz_offset, source, file_name, imported_at)
      SELECT 'many-' || i, folder_id, 'h-' || i, 'o/' || i, 's/' || i, 'l/' || i, mime, bytes, width, height, kind,
        favorite, taken_at_original, tz_offset, source, file_name, imported_at
      FROM n, photos p WHERE p.id = 'photo-01'`);
    let writes = 0;

    const read = await server.readAll("/photos", async () => {
      expect((await send([{ id: "photo-01", blur_score: ++writes }])).status).toBe(200);
    });

    expect(read.status).toBe(200);
    expect(writes).toBeGreaterThan(0);
  });

  it("휴지통에 있는 사진에도 쓰고, 되살렸을 때 그 점수로 목록에 나와야 한다", async () => {
    await sql("UPDATE photos SET deleted_at = '2026-12-01T00:00:00Z' WHERE id = 'photo-01'");

    expect((await send([{ id: "photo-01", blur_score: 4 }])).status).toBe(200);
    expect((await scores())["photo-01"]).toBeUndefined();
    expect((await server.readAll("/photos/trash")).pages.flat().find(({ id }: Json) => id === "photo-01")!.blur_score).toBe(4);

    expect((await request("POST", "/photos/restore", { photo_ids: ["photo-01"] })).status).toBe(200);
    expect((await scores())["photo-01"]).toBe(4);
  });

  it("없는 사진이 섞이면, 아무것도 쓰지 않고 그 사진을 알려야 한다", async () => {
    expect(await send([{ id: "photo-01", blur_score: 5 }, { id: "photo-gone", blur_score: 5 }])).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["photo-gone"] },
    });
    expect(await stored("photo-01")).toBeNull();
  });

  it.each([
    ["빈 목록", []],
    ["음수", [{ id: "photo-01", blur_score: -1 }]],
    ["숫자가 아닌 점수", [{ id: "photo-01", blur_score: "1" }]],
    ["점수 없음", [{ id: "photo-01" }]],
    ["null 점수", [{ id: "photo-01", blur_score: null }]],
    ["모르는 칸", [{ id: "photo-01", blur_score: 1, extra: 1 }]],
    ["같은 사진 두 번", [{ id: "photo-01", blur_score: 1 }, { id: "photo-01", blur_score: 2 }]],
    ["5,001장", Array.from({ length: 5_001 }, (_, i) => ({ id: i === 0 ? "photo-01" : `photo-x${i}`, blur_score: 1 }))],
  ])("%s이면 400이고 아무것도 쓰지 않아야 한다", async (_, photos) => {
    expect((await send(photos as Json[])).body.error).toBe("invalid_body");
    expect(await stored("photo-01")).toBeNull();
  });

  it("1e400처럼 무한대로 읽히는 점수는 400이어야 한다", async () => {
    const response = await server.fetch("/photos/blur", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: '{"photos": [{"id": "photo-01", "blur_score": 1e400}]}',
    });
    expect(response.status).toBe(400);
    expect(await stored("photo-01")).toBeNull();
  });
});

describe("정리 화면의 흐린 사진", () => {
  const dismissed = async () => (await server.readAll("/cleanup/dismissed")).pages.flat();

  it("흐린 사진을 다시 추천 안 함으로 하고 되돌렸을 때, 목록에 남았다가 빠져야 하고 다른 분류와 섞이지 않아야 한다", async () => {
    const before = await revision();
    const saved = await request("POST", "/cleanup/dismissed", { kind: "blurry", target_id: "photo-01" });
    expect(saved).toEqual({
      status: 200,
      body: { dismissed_suggestion: { kind: "blurry", target_id: "photo-01", dismissed_at: expect.stringMatching(/Z$/) } },
    });
    expect(await revision()).not.toBe(before);
    await request("POST", "/cleanup/dismissed", { kind: "screenshot", target_id: "photo-01" });

    expect(await dismissed()).toEqual([
      saved.body.dismissed_suggestion,
      { kind: "screenshot", target_id: "photo-01", dismissed_at: expect.any(String) },
    ]);

    expect(await request("POST", "/cleanup/dismissed/remove", { kind: "blurry", target_id: "photo-01" })).toEqual({
      status: 200,
      body: { dismissed_suggestion: null },
    });
    expect((await dismissed()).map(({ kind }) => kind)).toEqual(["screenshot"]);
  });

  it("휴지통에 있는 사진도 흐린 사진에서 뺄 수 있고 목록에 남아야 한다. 되살리면 그대로 빠져 있어야 한다", async () => {
    await sql("UPDATE photos SET deleted_at = '2026-12-01T00:00:00Z' WHERE id = 'photo-01'");
    expect((await request("POST", "/cleanup/dismissed", { kind: "blurry", target_id: "photo-01" })).status).toBe(200);
    expect((await dismissed()).map(({ target_id }) => target_id)).toEqual(["photo-01"]);

    expect((await request("POST", "/photos/restore", { photo_ids: ["photo-01"] })).status).toBe(200);
    expect(await dismissed()).toEqual([{ kind: "blurry", target_id: "photo-01", dismissed_at: expect.any(String) }]);
  });

  it("없는 사진이면 404이고 아무것도 남지 않아야 한다", async () => {
    expect((await request("POST", "/cleanup/dismissed", { kind: "blurry", target_id: "photo-gone" })).body).toEqual({
      error: "photo_not_found",
      photo_ids: ["photo-gone"],
    });
    expect(await dismissed()).toEqual([]);
  });
});
