import { describe, expect, it } from "vitest";
import { changeAttached } from "../src/changes.ts";
import { eraseDayMemos } from "../src/jobs/eraseDayMemos.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const ID = "0b9f7c1e-3a52-4d7e-9c1b-5e2f8a6d4c31";
const OTHER = "7d1c2b3a-4f5e-4a6b-8c7d-9e0f1a2b3c4d";
/** 시드의 하루 메모(memo-4)가 있는 날과 그다음 날. */
const DAY = "2026-10-02";
const NEXT = "2026-10-03";

const sql = async (text: string) => (await server.env()).DB.prepare(text).all<Json>();
const memos = async () => (await sql("SELECT * FROM memos ORDER BY rowid")).results;
const memo = async (id: string) => (await memos()).find((row) => row.id === id);
const records = async () => (await sql("SELECT * FROM photo_changes ORDER BY rowid")).results;
const add = (day: string, body: string, change_id?: string) => request("POST", "/memos", { day, body, change_id });
const edit = (id: string, body: string, change_id?: string) => request("PATCH", `/memos/${id}`, { body, change_id });
const remove = (id: string, change_id?: string) => request("POST", `/memos/${id}/remove`, { change_id });
const undo = (id: string) => request("POST", `/changes/${id}/undo`, {});

describe("하루 메모", () => {
  it("추가, 수정, 삭제하고 하나씩 되돌렸을 때, 그날만 바뀌고 처음으로 돌아가야 한다", async () => {
    await add(NEXT, "다음 날");
    await request("POST", "/memos", { photo_id: "photo-01", body: "사진 메모" });
    const before = await memos();

    const added = await add(DAY, "둘째 메모");
    expect([added.status, added.body.changed_count]).toEqual([200, 1]);
    expect(added.body.memos).toEqual([
      expect.objectContaining({ id: "memo-4" }),
      { id: expect.any(String), target_kind: "day", target_id: DAY, body: "둘째 메모", updated_at: expect.any(String) },
    ]);
    const created = added.body.memos[1];
    expect(await memos()).toEqual([...before, created]);

    const edited = await edit(created.id, "고침");
    expect(edited.body.memos[1]).toMatchObject({ id: created.id, body: "고침" });
    const removed = await remove(created.id);
    expect(removed.body.memos).toEqual([added.body.memos[0]]);
    expect(await memos()).toEqual(before);

    const restored = await undo(removed.body.change_id);
    expect(restored).toEqual({
      status: 200,
      body: { change_id: removed.body.change_id, changed_count: 1, photos: [], memos: edited.body.memos },
    });
    expect((await undo(edited.body.change_id)).body.memos[1]).toEqual(created);
    expect((await undo(added.body.change_id)).body.memos).toHaveLength(1);
    expect(await memos()).toEqual(before);
  });

  it.each(["2026-02-30", "2026-02-29", "2026-13-01", "2026-1-2", "2026-10-02T00:00:00Z", "2026-10-02\n", "day:2026-10-02", ""])(
    "날짜가 %j일 때, 저장하지 않고 400으로 거절해야 한다",
    async (day) => {
      expect(await add(day, "x")).toMatchObject({ status: 400, body: { error: "invalid_body", issues: [{ path: "day" }] } });
      expect(await records()).toEqual([]);
    },
  );

  it("윤년의 2월 29일일 때, 보낸 글자 그대로 저장해야 한다", async () => {
    expect((await add("2028-02-29", "윤일")).body.memos[0].target_id).toBe("2028-02-29");
  });

  it("사진과 날짜가 둘 다 있거나 없을 때, 또는 사진 id 자리에 날짜 기록의 글자가 왔을 때, 저장하지 않아야 한다", async () => {
    const before = await memos();
    expect((await request("POST", "/memos", { body: "x" })).status).toBe(400);
    expect((await request("POST", "/memos", { photo_id: "photo-01", day: DAY, body: "x" })).status).toBe(400);
    const photo_id = `day:${DAY}`;
    const missing = { status: 404, body: { error: "photo_not_found", photo_ids: [photo_id] } };
    expect(await request("POST", "/memos", { photo_id, body: "x" })).toEqual(missing);
    expect(await request("PATCH", "/photo-tags", { photo_ids: [photo_id], add_tag_ids: ["tag-sea"] })).toEqual(missing);
    expect(await request("POST", "/photos/trash", { photo_ids: [photo_id] })).toEqual(missing);
    expect([await memos(), await records()]).toEqual([before, []]);
  });

  it("나중에 고친 메모의 추가를 되돌렸을 때, 바꾸지 않고 어느 날인지 알려야 한다", async () => {
    const added = (await add(NEXT, "처음")).body;
    await edit(added.memos[0].id, "고침");

    expect(await undo(added.change_id)).toEqual({ status: 409, body: { error: "changed_later", photo_ids: [], day: NEXT } });
    expect((await memo(added.memos[0].id))!.body).toBe("고침");
  });

  it("고치기 직전에 다른 요청이 지웠을 때, 지운 메모가 되살아나지 않아야 한다", async () => {
    const { DB } = await server.env();
    const db = {
      prepare: (text: string) => DB.prepare(text),
      batch: async (statements: D1PreparedStatement[]) => {
        await remove("memo-4");
        return DB.batch(statements);
      },
    } as D1Database;
    const after = { "memo-4": { body: "늦은 글", updated_at: "2026-12-20T00:00:00Z" } };
    const late = { day: DAY, after, existingOnly: true, request: { id: ID, fingerprint: "x" } };

    expect(await changeAttached(db, "memos", late)).toEqual({ change_id: null, changed_count: 0, memos: [] });
    expect(await memo("memo-4")).toBeUndefined();
    expect((await records()).map(({ change_id }) => change_id)).not.toContain(`request:${ID}`);
  });

  it("바꾸거나 되돌릴 때마다, revision이 달라져야 한다", async () => {
    const revision = async () => (await request("GET", "/memos")).body.revision;
    const seen = [await revision()];
    for (const change of [() => add(NEXT, "새 글"), () => edit("memo-4", "고침"), () => remove("memo-4")]) {
      const { change_id } = (await change()).body;
      seen.push(await revision());
      await undo(change_id);
      seen.push(await revision());
    }
    expect(new Set(seen).size).toBe(7);
  });
});

describe("하루 메모 요청을 같은 change_id로 다시 보냈을 때", () => {
  it.each([
    ["추가", () => add(DAY, "새 글", ID)],
    ["수정", () => edit("memo-4", "고침", ID)],
    ["삭제", () => remove("memo-4", ID)],
  ])("%s하고 되돌린 뒤까지, 다시 쓰지 않고 지금 값을 줘야 한다", async (_, send) => {
    const original = await memos();
    const first = await send();
    expect(first.body).toMatchObject({ change_id: ID, changed_count: 1 });
    const saved = [await memos(), await records()];
    expect((await send()).body).toEqual({ ...first.body, replayed: true, undone: false });
    expect([await memos(), await records()]).toEqual(saved);

    expect((await undo(ID)).status).toBe(200);
    expect((await undo(ID)).body.error).toBe("already_undone");
    const again = await send();
    expect(again.body).toMatchObject({ replayed: true, undone: true, memos: original.filter(({ id }) => id === "memo-4") });
    expect(await memos()).toEqual(original);
  });

  it("동시에 여러 번 왔을 때, 메모가 하나만 생겨야 한다", async () => {
    const results = await Promise.all(Array.from({ length: 5 }, () => add(NEXT, "한 번만", ID)));
    expect(results.map(({ status }) => status)).toEqual([200, 200, 200, 200, 200]);
    expect((await memos()).filter(({ target_id }) => target_id === NEXT)).toHaveLength(1);
  });

  it("날짜나 글이 다르거나 날짜 대신 사진일 때, 쓰지 않고 거절해야 한다", async () => {
    await add(DAY, "새 글", ID);
    const before = await memos();
    for (const different of [
      () => add(NEXT, "새 글", ID),
      () => add(DAY, "다른 글", ID),
      () => request("POST", "/memos", { photo_id: "photo-01", body: "새 글", change_id: ID }),
      () => request("POST", "/memos", { photo_id: `day:${DAY}`, body: "새 글", change_id: ID }),
    ]) {
      expect(await different()).toEqual({ status: 409, body: { error: "change_id_reused", change_id: ID } });
    }
    expect(await memos()).toEqual(before);
  });
});

describe("eraseDayMemos", () => {
  const at = (time: string) => ({ clock: () => Date.parse(time) });
  /** 지금까지의 기록을 그 시각에 있었던 일로 바꾼다. 이미 옮긴 기록은 그대로 둔다. */
  const happenedAt = (time: string) =>
    sql(`UPDATE photo_changes SET
      undone_at = iif(undone_at > '2026-09-01', '${time}', undone_at),
      changed_at = iif(changed_at > '2026-09-01', '${time}', changed_at)`);
  const erase = async (time: string) => eraseDayMemos((await server.env()).DB, at(time));
  const REMOVED = "2026-01-01T00:00:00Z";
  const EXACTLY = "2026-01-31T00:00:00Z";
  const LATER = "2026-01-31T00:00:01Z";

  it("지운 지 30일이 넘었을 때만, 그 메모의 모든 기록에서 글을 없애고 줄은 남겨야 한다", async () => {
    const { id } = (await add(NEXT, "비밀 하나")).body.memos[0];
    await edit(id, "비밀 둘", ID);
    await remove(id);
    await happenedAt(REMOVED);
    const before = await records();

    expect(await erase(EXACTLY)).toBe(0);
    expect(await records()).toEqual(before);
    expect(await erase(LATER)).toBe(3);
    const after = await records();
    expect(JSON.stringify(after)).not.toContain("비밀");
    expect(after.map(({ change_id, photo_id, changed_at }) => [change_id, photo_id, changed_at])).toEqual(
      before.map(({ change_id, photo_id, changed_at }) => [change_id, photo_id, changed_at]),
    );
    expect(await erase(LATER)).toBe(0);
    expect(await records()).toEqual(after);
  });

  it("글을 없앤 뒤 되돌렸을 때, 이유와 날짜를 알리고 아무것도 쓰지 않아야 한다", async () => {
    const added = (await add(NEXT, "비밀", OTHER)).body;
    const { id } = added.memos[0];
    const edited = (await edit(id, "비밀 둘")).body;
    const removed = (await remove(id, ID)).body;
    await happenedAt(REMOVED);
    await erase(LATER);
    const before = [await memos(), await records()];

    for (const { change_id } of [removed, edited, added]) {
      expect(await undo(change_id)).toEqual({ status: 409, body: { error: "memo_erased", photo_ids: [], day: NEXT } });
    }
    // 응답을 못 받아 늦게 다시 온 요청도 메모를 만들지 않는다.
    expect((await remove(id, ID)).body).toMatchObject({ replayed: true, memos: [] });
    expect((await add(NEXT, "비밀", OTHER)).body).toMatchObject({ replayed: true, memos: [] });
    expect([await memos(), await records()]).toEqual(before);
  });

  it("지웠다가 되돌린 메모일 때, 아무리 지나도 글과 고친 기록이 그대로이고 계속 되돌릴 수 있어야 한다", async () => {
    const original = await memo("memo-4");
    const edited = (await edit("memo-4", "고친 글")).body;
    await undo((await remove("memo-4")).body.change_id);
    await happenedAt(REMOVED);
    const before = [await memos(), await records()];

    expect(await erase("2030-01-01T00:00:00Z")).toBe(0);
    expect([await memos(), await records()]).toEqual(before);
    expect((await undo(edited.change_id)).body.memos).toEqual([original]);
  });

  it("되돌렸다가 다시 지웠을 때, 마지막으로 지운 때부터 30일을 세야 한다", async () => {
    await undo((await remove("memo-4")).body.change_id);
    await happenedAt("2025-01-01T00:00:00Z");
    const again = (await remove("memo-4")).body;
    await happenedAt(REMOVED);

    expect(await erase(EXACTLY)).toBe(0);
    expect((await undo(again.change_id)).body.memos).toEqual([expect.objectContaining({ id: "memo-4", body: expect.any(String) })]);
    expect(await erase("2030-01-01T00:00:00Z")).toBe(0);
  });

  it("추가를 되돌려서 없어졌을 때, 되돌린 때부터 30일을 세야 한다", async () => {
    const added = (await add(NEXT, "비밀")).body;
    await happenedAt("2025-01-01T00:00:00Z");
    await undo(added.change_id);
    await happenedAt(REMOVED);

    expect(await erase(EXACTLY)).toBe(0);
    expect(await erase(LATER)).toBe(1);
    expect(JSON.stringify(await records())).not.toContain("비밀");
    expect((await undo(added.change_id)).body.error).toBe("already_undone");
  });

  it("같은 날의 다른 메모와 사진 메모의 기록은, 오래됐어도 그대로여야 한다", async () => {
    const kept = (await add(DAY, "남길 글")).body;
    const photoRemoved = (await request("POST", "/memos/memo-1/remove", {})).body;
    await remove("memo-4");
    await happenedAt(REMOVED);
    const others = async () => (await records()).filter(({ before_json, after_json }) => !(before_json + after_json).includes("memo-4"));
    const before = [await memos(), await others()];
    expect(before[1]).toHaveLength(2);

    expect(await erase(LATER)).toBe(1);
    expect([await memos(), await others()]).toEqual(before);
    expect((await undo(photoRemoved.change_id)).body.memos).toEqual([expect.objectContaining({ id: "memo-1" })]);
    expect((await undo(kept.change_id)).status).toBe(200);
  });

  it("중간에 실패했을 때, 아무 글도 없애지 않고 다음 실행이 모두 없애야 한다", async () => {
    const { id } = (await add(NEXT, "비밀 하나")).body.memos[0];
    await edit(id, "비밀 둘");
    await remove(id, ID);
    await happenedAt(REMOVED);
    const before = await records();
    await sql(`CREATE TRIGGER broken BEFORE UPDATE ON photo_changes WHEN old.change_id = '${ID}'
      BEGIN SELECT RAISE(ABORT, 'broken'); END`);
    await expect(erase(LATER)).rejects.toThrow("broken");
    expect(await records()).toEqual(before);

    await sql("DROP TRIGGER broken");
    expect(await erase(LATER)).toBe(3);
  });

  it("글을 없애도 이미 준 목록은 그대로라, revision이 바뀌지 않아야 한다", async () => {
    await remove("memo-4");
    await happenedAt(REMOVED);
    const before = (await request("GET", "/memos")).body;
    expect(await erase(LATER)).toBe(1);
    expect((await request("GET", "/memos")).body).toEqual(before);
  });
});
