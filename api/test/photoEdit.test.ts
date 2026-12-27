import { describe, expect, it } from "vitest";
import { changePhotos } from "../src/changes.ts";
import { editsMatch } from "../src/edit.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();

/** 목데이터: photo-01은 사진, photo-27은 15초(15,000ms) 동영상이다. */
const PHOTO = "photo-01";
const VIDEO = "photo-27";
const TURNED = '{"v":1,"turns":1}';

const photo = async (id: string) => (await server.request("GET", `/photos/${id}`)).body;
const stored = async (id: string) =>
  (await (await server.env()).DB.prepare("SELECT edit_json FROM photos WHERE id = ?").bind(id).first<{ edit_json: string | null }>())!.edit_json;
const patch = (photos: Json[], change_id?: string) => server.request("PATCH", "/photos", { change_id, photos });
/** 편집 화면을 열 때 `seen`을 보고 `edit`으로 저장한다. */
const saveEdit = (id: string, edit: unknown, seen: string | null, change_id?: string) =>
  patch([{ id, set: { edit_json: edit === null || typeof edit === "string" ? edit : JSON.stringify(edit) }, if_edit_json: seen }], change_id);

describe("PATCH /photos 편집", () => {
  it("편집을 저장했을 때, 정규화한 글자로 저장하고 목록과 응답에 글자 그대로 줘야 한다", async () => {
    const { status, body } = await saveEdit(PHOTO, { flip: false, turns: 1, v: 1, angle: -2.25 }, null);

    expect(status).toBe(200);
    expect(body.photos[0].edit_json).toBe('{"v":1,"turns":1,"angle":-2.3}');
    expect(await stored(PHOTO)).toBe('{"v":1,"turns":1,"angle":-2.3}');
    const listed = (await server.readAll("/photos")).pages.flat().find(({ id }: Json) => id === PHOTO)!;
    expect([listed.edit_json, listed.edited_from_id, "edit_save_id" in listed]).toEqual(['{"v":1,"turns":1,"angle":-2.3}', null, false]);
  });

  it("범위 밖의 값일 때, 400 edit_invalid이고 아무것도 바뀌지 않아야 한다", async () => {
    const { status, body } = await saveEdit(PHOTO, { v: 1, angle: 45.04 }, null);

    expect([status, body.error, body.photo_ids]).toEqual([400, "edit_invalid", [PHOTO]]);
    expect(await stored(PHOTO)).toBeNull();
  });

  it.each([
    ["사진에 길이", PHOTO, { v: 1, trim: { start_ms: 0, end_ms: 5000 } }],
    ["동영상에 각도", VIDEO, { v: 1, angle: 3 }],
    ["동영상에 색", VIDEO, { v: 1, color: { brightness: 10 } }],
  ])("%s를 보냈을 때, DB의 종류로 가려 400 edit_invalid여야 한다", async (_, id, edit) => {
    const { status, body } = await saveEdit(id, edit, null);

    expect([status, body.error, body.photo_ids]).toEqual([400, "edit_invalid", [id]]);
    expect(await stored(id)).toBeNull();
  });

  it("동영상에 돌리기, 자르기, 길이를 보냈을 때, 저장되어야 한다", async () => {
    const edit = { v: 1, turns: 3, crop: { x: 0, y: 0, w: 0.5, h: 0.5 }, trim: { start_ms: 1000, end_ms: 15000 } };
    expect((await saveEdit(VIDEO, edit, null)).status).toBe(200);
    expect(await stored(VIDEO)).toBe('{"v":1,"turns":3,"crop":{"x":0,"y":0,"w":0.5,"h":0.5},"trim":{"start_ms":1000,"end_ms":15000}}');
  });

  it("길이가 영상보다 길 때, 409 trim_out_of_range이고 영상 길이를 함께 줘야 한다", async () => {
    const { status, body } = await saveEdit(VIDEO, { v: 1, trim: { start_ms: 0, end_ms: 15001 } }, null);

    expect([status, body]).toEqual([409, { error: "trim_out_of_range", photos: [{ id: VIDEO, duration_ms: 15000 }] }]);
    expect(await stored(VIDEO)).toBeNull();
  });

  it("편집을 바꾸는데 if_edit_json이 없거나, 편집이 아닌데 있을 때, 400이어야 한다", async () => {
    expect((await patch([{ id: PHOTO, set: { edit_json: TURNED } }])).status).toBe(400);
    expect((await patch([{ id: PHOTO, set: { favorite: true }, if_edit_json: null }])).status).toBe(400);
  });

  it("두 요청이 같은 if_edit_json으로 왔을 때, 뒤 것은 409 edit_conflict이고 지금 값을 줘야 한다", async () => {
    expect((await saveEdit(PHOTO, TURNED, null)).status).toBe(200);
    const late = await saveEdit(PHOTO, { v: 1, flip: true }, null);

    expect([late.status, late.body]).toEqual([409, { error: "edit_conflict", photos: [{ id: PHOTO, edit_json: TURNED }] }]);
    expect(await stored(PHOTO)).toBe(TURNED);
  });

  it("같은 편집을 다른 글자로 if_edit_json에 보냈을 때, 409가 아니어야 한다", async () => {
    await saveEdit(PHOTO, TURNED, null);
    const { status } = await saveEdit(PHOTO, { v: 1, flip: true }, '{ "turns": 1.0, "flip": false, "v": 1 }');

    expect(status).toBe(200);
    expect(await stored(PHOTO)).toBe('{"v":1,"flip":true}');
  });

  it("읽은 뒤 쓰기 전에 다른 기기가 바꿨을 때, 쓰는 트랜잭션 안의 조건이 막아야 한다", async () => {
    const { DB } = await server.env();
    // 이 요청이 확인을 마친 뒤 쓰기 직전에 다른 기기의 저장이 끼어든다.
    const interrupted = {
      prepare: (sql: string) => DB.prepare(sql),
      batch: async (statements: D1PreparedStatement[]) => {
        expect((await saveEdit(PHOTO, TURNED, null)).status).toBe(200);
        return DB.batch(statements);
      },
    } as D1Database;
    const checks = JSON.stringify([{ id: PHOTO, if_edit_json: null, trim_end_ms: null }]);
    const result = await changePhotos(interrupted, "edit", [{ id: PHOTO, after: { edit_json: '{"v":1,"flip":true}' } }], 1, undefined, undefined, {
      data: checks,
      sql: editsMatch,
    });

    expect(result.changed_count).toBe(0);
    expect(await stored(PHOTO)).toBe(TURNED);
  });

  it("답을 못 받아 같은 change_id로 다시 보냈을 때, 자기 편집 때문에 409가 아니라 200 replay여야 한다", async () => {
    const change_id = crypto.randomUUID();
    const first = await saveEdit(PHOTO, TURNED, null, change_id);
    // 다른 글자로 적힌 같은 편집도 같은 요청이다.
    const again = await saveEdit(PHOTO, { turns: 1, v: 1, flip: false }, null, change_id);

    expect(first.status).toBe(200);
    expect([again.status, again.body]).toEqual([200, { ...first.body, replayed: true, undone: false }]);
  });

  it("409 뒤 새 change_id와 새로 읽은 값으로 보냈을 때, 저장되어야 한다", async () => {
    await saveEdit(PHOTO, TURNED, null);
    const change_id = crypto.randomUUID();
    expect((await saveEdit(PHOTO, { v: 1, flip: true }, null, change_id)).status).toBe(409);

    expect((await saveEdit(PHOTO, { v: 1, flip: true }, TURNED, crypto.randomUUID())).status).toBe(200);
    // 막힌 요청은 남지 않아서 같은 id로 고쳐 보낼 수도 있다.
    expect((await saveEdit(PHOTO, { v: 1 }, '{"v":1,"flip":true}', change_id)).status).toBe(200);
    expect(await stored(PHOTO)).toBeNull();
  });

  it("편집과 원래대로를 되돌렸을 때, 앞의 값으로 돌아가고 기록에 edit_json이 남아야 한다", async () => {
    const saved = await saveEdit(PHOTO, TURNED, null);
    const reset = await saveEdit(PHOTO, null, TURNED);
    const { DB } = await server.env();
    const record = await DB.prepare("SELECT action, before_json, after_json FROM photo_changes WHERE change_id = ?")
      .bind(reset.body.change_id)
      .first<Json>();
    expect(record).toEqual({ action: "edit", before_json: JSON.stringify({ edit_json: TURNED }), after_json: '{"edit_json":null}' });

    expect((await server.request("POST", `/changes/${reset.body.change_id}/undo`, {})).status).toBe(200);
    expect(await stored(PHOTO)).toBe(TURNED);
    expect((await server.request("POST", `/changes/${saved.body.change_id}/undo`, {})).status).toBe(200);
    expect(await stored(PHOTO)).toBeNull();
  });

  it("편집한 뒤 다시 고쳤으면, 처음 편집은 되돌리지 않아야 한다", async () => {
    const saved = await saveEdit(PHOTO, TURNED, null);
    await saveEdit(PHOTO, { v: 1, flip: true }, TURNED);

    const undone = await server.request("POST", `/changes/${saved.body.change_id}/undo`, {});
    expect([undone.status, undone.body.error]).toEqual([409, "changed_later"]);
    expect(await stored(PHOTO)).toBe('{"v":1,"flip":true}');
  });

  it("편집이 있는 사진에 편집이 아닌 값을 보냈을 때, if_edit_json 없이 바뀌고 편집은 그대로여야 한다", async () => {
    await saveEdit(PHOTO, TURNED, null);
    const { status } = await patch([{ id: PHOTO, set: { place_detail: "애월읍 · 제주", favorite: true } }]);

    expect(status).toBe(200);
    expect([(await photo(PHOTO)).place_detail, await stored(PHOTO)]).toEqual(["애월읍 · 제주", TURNED]);
  });

  it("여러 장 중 한 장의 편집이 어긋났을 때, 아무 사진도 바뀌지 않아야 한다", async () => {
    await saveEdit(PHOTO, TURNED, null);
    const { status } = await server.request("PATCH", "/photos", {
      confirmed_count: 2,
      photos: [
        { id: "photo-02", set: { favorite: true } },
        { id: PHOTO, set: { edit_json: '{"v":1,"flip":true}' }, if_edit_json: null },
      ],
    });

    expect(status).toBe(409);
    expect([(await photo("photo-02")).favorite, await stored(PHOTO)]).toEqual([false, TURNED]);
  });
});
