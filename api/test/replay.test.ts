import { describe, expect, it } from "vitest";
import { changeAttached, changeOnce, changePhotos } from "../src/changes.ts";
import { purgeTrash } from "../src/jobs/purgeTrash.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const ID = "0b9f7c1e-3a52-4d7e-9c1b-5e2f8a6d4c31";
const photo = async (id: string) => (await request("GET", `/photos/${id}`)).body;
const undo = (id: string, confirmed_count?: number) => request("POST", `/changes/${id}/undo`, { confirmed_count });
const edit = (set: Json, change_id?: string) => request("PATCH", "/photos", { change_id, photos: [{ id: "photo-01", set }] });
const trash = (photo_ids: string[], change_id?: string) =>
  request("POST", "/photos/trash", { change_id, photo_ids, confirmed_count: photo_ids.length });
const restore = (photo_ids: string[]) => request("POST", "/photos/restore", { photo_ids, confirmed_count: photo_ids.length });
const sql = async (text: string) => (await server.env()).DB.prepare(text).all<Json>();

/** 변경 요청이 건드릴 수 있는 테이블 전부. 폴더의 시각과 변경 기록도 본다. */
const everything = async () => {
  const tables = ["photos", "folders", "memos", "links", "photo_tags", "photo_changes"];
  return Promise.all(tables.map(async (table) => (await sql(`SELECT * FROM ${table} ORDER BY rowid`)).results));
};

/** 종류마다 요청 하나와, 같은 주소로 보낸 다른 내용. */
const CHANGES: [string, string, Json, Json][] = [
  ["PATCH", "/photos", { photos: [{ id: "photo-01", set: { place_name: "제주" } }] }, { photos: [{ id: "photo-01", set: { place_name: "부산" } }] }],
  ["POST", "/photos/trash", { photo_ids: ["photo-01"] }, { photo_ids: ["photo-02"] }],
  ["POST", "/photos/restore", { photo_ids: ["photo-trashed"] }, { photo_ids: ["photo-01"] }],
  ["POST", "/memos", { photo_id: "photo-01", body: "새 메모" }, { photo_id: "photo-01", body: "다른 메모" }],
  ["PATCH", "/memos/memo-1", { body: "고친 메모" }, { body: "다른 메모" }],
  ["POST", "/links", { photo_id: "photo-01", url: "https://a.example", label: null, app: null }, { photo_id: "photo-01", url: "https://b.example", label: null, app: null }],
  ["PATCH", "/links/link-1", { label: "고친 이름" }, { label: "다른 이름" }],
  ["PATCH", "/photo-tags", { photo_ids: ["photo-01"], add_tag_ids: ["tag-best"] }, { photo_ids: ["photo-01"], remove_tag_ids: ["tag-best"] }],
];
const REMOVALS: [string, string, Json][] = [
  ["POST", "/memos/memo-1/remove", {}],
  ["POST", "/links/link-1/remove", {}],
];
const ALL = [...CHANGES.map(([method, path, body]): [string, string, Json] => [method, path, body]), ...REMOVALS];
const send = (method: string, path: string, body: Json, change_id = ID) => {
  // 목데이터의 휴지통 사진 id를 몰라도 되게 photo-03을 버려 두고 쓴다.
  const text = JSON.stringify(body).replace("photo-trashed", "photo-03");
  return request(method, path, { ...JSON.parse(text), change_id });
};

describe("같은 change_id로 다시 온 요청", () => {
  it.each(ALL)("%s %s를 한 번 더 보냈을 때, 처음과 같은 결과를 주고 아무것도 다시 쓰지 않아야 한다", async (method, path, body) => {
    await trash(["photo-03"]);
    const first = await send(method, path, body);
    expect([first.status, first.body.change_id, first.body.changed_count]).toEqual([200, ID, 1]);
    expect(first.body).not.toHaveProperty("replayed");
    const after = await everything();

    expect(await send(method, path, body)).toEqual({ status: 200, body: { ...first.body, replayed: true, undone: false } });
    expect(await everything()).toEqual(after);
  });

  it.each(CHANGES)("%s %s를 다른 내용으로 보냈을 때, 거절하고 아무것도 바꾸지 않아야 한다", async (method, path, body, other) => {
    await trash(["photo-03"]);
    await send(method, path, body);
    const after = await everything();

    expect(await send(method, path, other)).toEqual({ status: 409, body: { error: "change_id_reused", change_id: ID } });
    expect(await everything()).toEqual(after);
  });

  it("같은 본문을 다른 주소로 보냈을 때, 다른 요청으로 보고 거절해야 한다", async () => {
    await trash(["photo-01"], ID);
    const other = await request("POST", "/photos/restore", { photo_ids: ["photo-01"], confirmed_count: 1, change_id: ID });

    expect(other.body.error).toBe("change_id_reused");
    expect((await photo("photo-01")).deleted_at).not.toBeNull();
  });

  it("서버가 만든 id를 앱이 새 변경에 썼을 때, 그 변경에 섞지 않고 거절해야 한다", async () => {
    const { body } = await edit({ place_name: "제주" });
    expect((await trash(["photo-02"], body.change_id)).body).toEqual({ error: "change_id_reused", change_id: body.change_id });
    expect((await photo("photo-02")).deleted_at).toBeNull();
  });

  it("키와 사진의 순서만 다를 때, 같은 요청으로 봐야 한다", async () => {
    const a = { id: "photo-01", set: { place_name: "제주", location_override: { lat: 33.5, lng: 126.5 } } };
    const b = { id: "photo-02", set: { favorite: true } };
    await request("PATCH", "/photos", { change_id: ID, photos: [a, b], confirmed_count: 2 });
    const reordered = { set: { location_override: { lng: 126.5, lat: 33.5 }, place_name: "제주" }, id: "photo-01" };
    const again = await request("PATCH", "/photos", { confirmed_count: 2, photos: [b, reordered], change_id: ID });

    expect([again.status, again.body.replayed]).toEqual([200, true]);
  });

  it("날짜를 바꾼 응답을 못 받아 다시 보낸 뒤 되돌렸을 때, 처음 날짜로 돌아가야 한다", async () => {
    const before = await photo("photo-01");
    // Swift의 UUID는 대문자로 나온다.
    const id = ID.toUpperCase();
    await edit({ taken_at_override: "2020-01-01T00:00:00Z" }, id);
    await edit({ taken_at_override: "2020-01-01T00:00:00Z" }, id);

    expect((await undo(id)).status).toBe(200);
    expect(await photo("photo-01")).toEqual(before);
  });

  it("그 사이에 되돌려졌을 때, 다시 바꾸지 않고 되돌려졌다고 알려야 한다", async () => {
    const before = await photo("photo-01");
    await edit({ place_name: "제주" }, ID);
    await undo(ID);
    const again = await edit({ place_name: "제주" }, ID);

    expect(again.body).toMatchObject({ change_id: ID, changed_count: 1, replayed: true, undone: true });
    expect(again.body.photos[0].place_name).toBe(before.place_name);
    expect(await photo("photo-01")).toEqual(before);
  });

  it("그 사이에 사진이 또 바뀌었을 때, 나중 값을 두고 그 값을 알려야 한다", async () => {
    await edit({ place_name: "제주" }, ID);
    await edit({ place_name: "부산" });
    const again = await edit({ place_name: "제주" }, ID);

    expect([again.body.replayed, again.body.photos[0].place_name]).toEqual([true, "부산"]);
    expect((await photo("photo-01")).place_name).toBe("부산");
    expect((await undo(ID)).body.error).toBe("changed_later");
  });

  it("처음에 바뀐 것이 없던 요청이 복구한 뒤 다시 왔을 때, 사진을 휴지통에 넣지 않아야 한다", async () => {
    await trash(["photo-01"]);
    expect((await trash(["photo-01"], ID)).body).toMatchObject({ change_id: null, changed_count: 0 });
    await restore(["photo-01"]);

    expect((await trash(["photo-01"], ID)).body).toMatchObject({ change_id: null, changed_count: 0, replayed: true, undone: false });
    expect((await photo("photo-01")).deleted_at).toBeNull();
    expect((await undo(ID)).body.error).toBe("change_not_found");
  });

  it("바뀐 것이 없던 링크 수정이 링크를 없앤 뒤 다시 왔을 때, 그 사진의 남은 링크를 줘야 한다", async () => {
    const { results } = await sql("SELECT * FROM links WHERE id = 'link-1'");
    const { photo_id, label } = results[0]!;
    const added = await request("POST", "/links", { photo_id, url: "https://a.example", label: null, app: null });
    const same = () => request("PATCH", "/links/link-1", { label, change_id: ID });
    expect((await same()).body.changed_count).toBe(0);
    await request("POST", "/links/link-1/remove", {});

    expect((await same()).body).toMatchObject({ replayed: true, links: added.body.links.filter(({ id }: Json) => id !== "link-1") });
  });

  it("여러 장을 되돌릴 때, 요청을 남긴 줄이 장 수에 들어가지 않아야 한다", async () => {
    await trash(["photo-01", "photo-02"], ID);
    expect((await undo(ID, 3)).body).toEqual({ error: "confirmation_required", target_count: 2 });
    expect((await undo(ID, 2)).body.changed_count).toBe(2);
  });

  it("거절된 요청이었을 때, 같은 id로 고쳐 보내면 실행해야 한다", async () => {
    const photo_ids = ["photo-01", "photo-02"];
    await sql("UPDATE photos SET purge_run_id = 'run' WHERE id = 'photo-02'");
    expect((await request("POST", "/photos/trash", { photo_ids, change_id: ID })).body.error).toBe("confirmation_required");
    expect((await trash(photo_ids, ID)).body.error).toBe("photo_purging");
    expect((await trash(["photo-01", "none"], ID)).body.error).toBe("photo_not_found");
    await sql("UPDATE photos SET purge_run_id = NULL WHERE id = 'photo-02'");

    const done = await trash(photo_ids, ID);
    expect([done.body.changed_count, done.body.replayed]).toEqual([2, undefined]);
  });

  it("id가 UUID가 아니거나, 링크에 id 말고 바꿀 값이 없을 때, 400으로 거절해야 한다", async () => {
    expect((await edit({ favorite: true }, "my-change")).status).toBe(400);
    expect((await request("PATCH", "/links/link-1", { change_id: ID })).status).toBe(400);
  });
});

describe("같은 change_id가 동시에 왔을 때", () => {
  it.each(ALL)("%s %s는 한 번만 바뀌고 모두 성공으로 답해야 한다", async (method, path, body) => {
    await trash(["photo-03"]);
    const results = await Promise.all(Array.from({ length: 5 }, () => send(method, path, body)));

    expect(results.map(({ status }) => status)).toEqual([200, 200, 200, 200, 200]);
    expect(results.filter(({ body }) => body.replayed === undefined)).toHaveLength(1);
    expect((await sql(`SELECT * FROM photo_changes WHERE change_id = '${ID}'`)).results).toHaveLength(1);
  });

  /** `interrupt`를 쓰기(batch) 직전에 끼워 넣는다. */
  const interrupted = async (interrupt: () => Promise<unknown>) => {
    const { DB } = await server.env();
    return {
      prepare: (text: string) => DB.prepare(text),
      batch: async (statements: D1PreparedStatement[]) => {
        await interrupt();
        return DB.batch(statements);
      },
    } as D1Database;
  };
  /** 앱이 보낸 것과 같은 수정을 실행한다. */
  const editLate = async (place_name: string, interrupt: () => Promise<unknown>) => {
    const db = await interrupted(interrupt);
    const body = { change_id: ID, photos: [{ id: "photo-01", set: { place_name } }] };
    return changeOnce(db, { method: "PATCH", path: "/photos" }, body, { table: "photos", photoIds: ["photo-01"] }, (request) =>
      changePhotos(db, "edit", [{ id: "photo-01", after: { place_name } }], undefined, request),
    );
  };

  it("쓰기 직전에 같은 요청이 끝나고 사진이 또 바뀌었을 때, 나중 값을 덮지 않아야 한다", async () => {
    const result = await editLate("제주", async () => {
      await edit({ place_name: "제주" }, ID);
      await edit({ place_name: "부산" });
    });

    expect(result).toMatchObject({ change_id: ID, replayed: true, photos: [{ place_name: "부산" }] });
    expect((await photo("photo-01")).place_name).toBe("부산");
  });

  it("쓰기 직전에 같은 요청이 끝나고 다른 값으로 바뀐 사진을 지우는 중일 때도, 사진을 다시 쓰지 않아야 한다", async () => {
    await editLate("제주", async () => {
      await edit({ place_name: "제주" }, ID);
      await edit({ place_name: "부산" });
      await sql("UPDATE photos SET purge_run_id = 'run' WHERE id = 'photo-01'");
    });
    expect((await photo("photo-01")).place_name).toBe("부산");
  });

  it("쓰기 직전에 같은 id의 다른 요청이 끝났을 때, 거절하고 먼저 끝난 값을 둬야 한다", async () => {
    await expect(editLate("제주", () => edit({ place_name: "부산" }, ID))).rejects.toMatchObject({ code: "change_id_reused" });
    expect((await photo("photo-01")).place_name).toBe("부산");
  });

  it("쓰기 직전에 메모가 없어졌을 때, 끝난 요청으로 남기지 않아야 한다", async () => {
    const db = await interrupted(() => request("POST", "/memos/memo-1/remove", {}));
    const after = { "memo-1": { body: "늦은 글", updated_at: "2026-12-20T00:00:00Z" } };
    await changeAttached(db, "memos", { photoIds: ["photo-40"], after, existingOnly: true, request: { id: ID, fingerprint: "x" } });

    expect((await request("PATCH", "/memos/memo-1", { body: "늦은 글", change_id: ID })).body.error).toBe("memo_not_found");
  });

  it("메모를 같은 초에 같은 글로 고쳤을 때도, 다른 글로 다시 온 요청을 알아볼 수 있게 기록해야 한다", async () => {
    const { body, updated_at } = (await sql("SELECT * FROM memos WHERE id = 'memo-1'")).results[0]!;
    const { DB } = await server.env();
    const same = { photoIds: ["photo-40"], after: { "memo-1": { body, updated_at } }, existingOnly: true };

    expect(await changeAttached(DB, "memos", same)).toMatchObject({ changed_count: 1, memos: [{ body, updated_at }] });
  });
});

describe("사진이나 메모가 없어졌을 때", () => {
  it("없는 메모를 고치려던 요청은, 다시 보내도 성공이 아니라 없다고 답해야 한다", async () => {
    await request("POST", "/memos/memo-1/remove", {});
    for (let i = 0; i < 2; i++) {
      expect((await request("PATCH", "/memos/memo-1", { body: "늦은 글", change_id: ID })).body.error).toBe("memo_not_found");
    }
  });

  it("사진을 완전히 지운 뒤 메모 요청이 다시 왔을 때, 메모를 만들지 않고 메모 글의 흔적도 남지 않아야 한다", async () => {
    const OTHER = "7d1c2b3a-4f5e-4a6b-8c7d-9e0f1a2b3c4d";
    const add = (body: string, change_id: string) => request("POST", "/memos", { photo_id: "photo-40", body, change_id });
    await add("지울 글", ID);
    await add("또 다른 글", OTHER);
    const MOVED = "1f2e3d4c-5b6a-4978-8a9b-0c1d2e3f4a5b";
    const favorite = (id: string) => ({ id, set: { favorite: true } });
    const move = () =>
      request("PATCH", "/photos", { change_id: MOVED, photos: [favorite("photo-40"), favorite("photo-01")], confirmed_count: 2 });
    await move();
    await sql("UPDATE photos SET deleted_at = '2020-01-01T00:00:00Z' WHERE id = 'photo-40'");
    const env = await server.env();
    const { r2_key } = (await sql("SELECT r2_key FROM photos WHERE id = 'photo-40'")).results[0]!;
    await env.BUCKET.put(r2_key, "x");
    expect((await purgeTrash(env, { photoIds: ["photo-40"] })).purged_photo_ids).toEqual(["photo-40"]);

    expect((await add("지울 글", ID)).body).toEqual({ change_id: ID, changed_count: 1, replayed: true, undone: false, memos: [] });
    const moved = (await move()).body;
    expect([moved.replayed, moved.changed_count, moved.photos.map(({ id }: Json) => id)]).toEqual([true, 2, ["photo-01"]]);
    const { results } = await sql(`SELECT after_json FROM photo_changes WHERE change_id IN ('request:${ID}', 'request:${OTHER}')`);
    expect(results).toHaveLength(2);
    // 글이 달라도 남긴 값이 같다. 글로 만든 해시가 들어 있으면 짧은 글은 맞혀 볼 수 있다.
    expect(results[0]).toEqual(results[1]);
  });
});
