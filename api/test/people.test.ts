import { describe, expect, it } from "vitest";
import { purgeTrash } from "../src/jobs/purgeTrash.ts";
import app from "../src/index.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const rows = async (path: string): Promise<Json[]> => (await server.readAll(path)).pages.flat();
const tag = async (id: string) => (await rows("/tags")).find((row) => row.id === id);
const face = async (id: string) => (await rows("/faces")).find((row) => row.id === id);
const faceTags = async (ids: string[]) =>
  Object.fromEntries((await rows("/faces")).filter(({ id }) => ids.includes(id)).map(({ id, tag_id }) => [id, tag_id]));
const photosTagged = async (tagId: string) =>
  (await rows("/photo-tags")).filter(({ tag_id }) => tag_id === tagId).map(({ photo_id }) => photo_id as string).sort();
const hidden = async () => rows("/people/hidden");
const revision = async () => (await request("GET", "/tags")).body.revision;
const sql = async (text: string) => (await server.env()).DB.prepare(text).run();
const count = async (table: string, where = "TRUE") =>
  (await server.env()).DB.prepare(`SELECT count(*) AS n FROM ${table} WHERE ${where}`).first<number>("n");

/** 시드의 이름 없는 얼굴 묶음. 앱은 같은 얼굴끼리 묶어서 한 번에 이름을 붙인다. */
const FACES_A = ["face-a-1", "face-a-2", "face-a-3", "face-a-4"];
const PHOTOS_A = ["photo-28", "photo-29", "photo-31", "photo-39"];

/** 앱처럼 요청마다 change_id를 새로 정해 보낸다. */
const name = (face_ids: string[], to: Json, confirmed_count?: number, change_id: string = crypto.randomUUID()) =>
  request("POST", "/faces/name", { face_ids, ...to, confirmed_count, change_id });
const merge = (id: string, into: string, confirmed_count?: number, change_id: string = crypto.randomUUID()) =>
  request("POST", `/people/${id}/merge`, { into, confirmed_count, change_id });
const unname = (face_ids: string[], tag_id: string, confirmed_count?: number, change_id: string = crypto.randomUUID()) =>
  request("POST", "/faces/unname", { face_ids, tag_id, confirmed_count, change_id });
const rename = (id: string, newName: string) => request("PATCH", `/people/${id}`, { name: newName });
const setHidden = (kind: string, target_ids: string[], isHidden = true) =>
  request("POST", "/people/hidden", { kind, target_ids, hidden: isHidden });
const undo = (changeId: string, confirmed_count?: number) => request("POST", `/changes/${changeId}/undo`, { confirmed_count });
const untag = (photo_ids: string[], tagId: string) =>
  request("PATCH", "/photo-tags", { photo_ids, remove_tag_ids: [tagId], confirmed_count: photo_ids.length });

/** 사람, 얼굴, 사진에 붙은 태그, 숨긴 것 전부. 바뀌지 않았는지 볼 때 쓴다. */
const snapshot = async () => ({
  tags: await rows("/tags"),
  faces: await rows("/faces"),
  photoTags: (await rows("/photo-tags")).map(({ photo_id, tag_id }) => `${photo_id}:${tag_id}`).sort(),
  hidden: await hidden(),
});

describe("읽기", () => {
  it("얼굴 목록을 받았을 때, 위치와 벡터가 JSON 값으로 와야 한다", async () => {
    const faces = await rows("/faces");
    expect(faces).toHaveLength(11);
    expect(faces[0]).toEqual({
      id: "face-mom-1",
      photo_id: "photo-28",
      tag_id: "tag-mom",
      bbox: { x: 0.3, y: 0.2, width: 0.2, height: 0.2 },
      embedding: [0.9, 0.1, 0],
    });
  });

  it("벡터가 JSON 배열 글자가 아니거나 BLOB일 때, 목록은 200이고 그 얼굴의 벡터만 null이어야 한다", async () => {
    await sql(`INSERT INTO faces VALUES
      ('face-blob', 'photo-28', NULL, '{"x":0,"y":0,"width":0.1,"height":0.1}', X'00FF10'),
      ('face-text', 'photo-28', NULL, '{"x":0,"y":0,"width":0.1,"height":0.1}', 'not json'),
      ('face-object', 'photo-28', NULL, '{"x":0,"y":0,"width":0.1,"height":0.1}', '{"v":1}')`);
    const { status, pages } = await server.readAll("/faces");
    const faces = pages.flat();

    expect(status).toBe(200);
    expect(faces).toHaveLength(14);
    for (const id of ["face-blob", "face-text", "face-object"]) {
      expect(faces.find((row) => row.id === id)).toMatchObject({ id, embedding: null });
    }
    expect((await face("face-mom-1"))!.embedding).toEqual([0.9, 0.1, 0]);
  });

  it("숨긴 인물 목록은, 정리 화면에서 다시 추천 안 함을 누른 것을 빼고 줘야 한다", async () => {
    await sql("INSERT INTO dismissed_suggestions VALUES ('large_video', 'photo-01', '2026-12-01T00:00:00Z')");
    await setHidden("hidden_person", ["tag-mom"]);
    expect(await hidden()).toEqual([{ kind: "hidden_person", target_id: "tag-mom", dismissed_at: expect.any(String) }]);
  });
});

describe("이름 바꾸기", () => {
  it("바꿨을 때, 태그 목록에 새 이름이 나오고 revision이 달라져야 한다", async () => {
    const before = await revision();
    const { status, body } = await rename("tag-jimin", "  민지 ");

    expect([status, body]).toEqual([200, { id: "tag-jimin", kind: "person", name: "민지", status: "fixed", created_at: null }]);
    expect(await tag("tag-jimin")).toEqual(body);
    expect(await revision()).not.toBe(before);
  });

  it("같은 종류의 다른 사람이 쓰는 이름일 때, 바꾸지 않고 그 사람을 알려야 한다", async () => {
    const before = await snapshot();
    expect(await rename("tag-jimin", "엄마")).toEqual({
      status: 409,
      body: { error: "tag_name_taken", tag: { id: "tag-mom", kind: "person", name: "엄마", status: "fixed", created_at: null } },
    });
    expect(await snapshot()).toEqual(before);
  });

  it("사람과 반려동물, 다른 태그와는 이름이 같아도 바꿔야 한다", async () => {
    expect((await rename("tag-kongi", "엄마")).status).toBe(200);
    expect((await rename("tag-jimin", "바다")).status).toBe(200);
  });

  it("같은 이름으로 바꿨을 때, 그대로 주고 revision은 그대로여야 한다", async () => {
    const before = await revision();
    expect((await rename("tag-mom", "엄마")).body).toEqual(await tag("tag-mom"));
    expect(await revision()).toBe(before);
  });

  it("사람이나 반려동물이 아니거나 이름이 비었을 때, 바꾸지 않아야 한다", async () => {
    expect(await rename("tag-sea", "바닷가")).toEqual({ status: 404, body: { error: "tag_not_found", tag_ids: ["tag-sea"] } });
    expect(await rename("tag-none", "누구")).toEqual({ status: 404, body: { error: "tag_not_found", tag_ids: ["tag-none"] } });
    expect(await rename("tag-mom", " ")).toEqual({ status: 400, body: { error: "tag_name_empty" } });
    expect((await tag("tag-mom"))!.name).toBe("엄마");
  });
});

describe("반려동물 더하기", () => {
  it("더했을 때, 임시가 아닌 반려동물로 만들어져야 한다", async () => {
    const { status, body } = await request("POST", "/people", { kind: "pet", name: "보리" });
    expect([status, body]).toEqual([201, { id: expect.any(String), kind: "pet", name: "보리", status: "fixed", created_at: null }]);
    expect(await tag(body.id)).toEqual(body);
  });

  it("이미 있는 반려동물 이름이면 만들지 않고 그 반려동물을, 사람 이름이면 그대로 만들어야 한다", async () => {
    expect(await request("POST", "/people", { kind: "pet", name: "콩이" })).toEqual({
      status: 409,
      body: { error: "tag_name_taken", tag: await tag("tag-kongi") },
    });
    expect((await request("POST", "/people", { kind: "pet", name: "엄마" })).status).toBe(201);
    expect((await request("POST", "/people", { kind: "person", name: "새 사람" })).status).toBe(400);
  });
});

describe("얼굴에 이름 붙이기", () => {
  it("새 이름을 붙였을 때, 얼굴과 그 얼굴이 나온 사진 모두에 그 사람이 붙어야 한다", async () => {
    const { status, body } = await name(FACES_A, { name: "이나무" }, 4);

    expect(status).toBe(200);
    const person = { id: expect.any(String), kind: "person", name: "이나무", status: "fixed" };
    expect(body).toMatchObject({ change_id: expect.any(String), tag: person, merged: null, merged_was_hidden: false });
    expect(body.face_ids.sort()).toEqual(FACES_A);
    expect(body.photo_ids.sort()).toEqual(PHOTOS_A);
    expect(await tag(body.tag.id)).toEqual(body.tag);
    expect(Object.values(await faceTags(FACES_A))).toEqual(FACES_A.map(() => body.tag.id));
    expect(await photosTagged(body.tag.id)).toEqual(PHOTOS_A);
  });

  it("이미 그 사람이 붙은 사진이 있을 때, 그 사진은 바뀐 사진에서 빠지고 되돌려도 태그가 남아야 한다", async () => {
    const mom = await photosTagged("tag-mom");
    expect(mom).toEqual(expect.arrayContaining(["photo-28", "photo-39"]));

    const { body } = await name(FACES_A, { tag_id: "tag-mom" }, 4);
    expect(body.photo_ids.sort()).toEqual(["photo-29", "photo-31"]);
    expect(await photosTagged("tag-mom")).toEqual([...mom, "photo-29", "photo-31"].sort());

    expect((await undo(body.change_id, 2)).status).toBe(200);
    expect(await photosTagged("tag-mom")).toEqual(mom);
    expect(Object.values(await faceTags(FACES_A))).toEqual([null, null, null, null]);
  });

  it("새 이름을 붙인 것을 되돌렸을 때, 얼굴은 이름이 없어지고 그 이름도 없어져야 한다", async () => {
    const before = await snapshot();
    const { body } = await name(FACES_A, { name: "이나무" }, 4);

    const undone = await undo(body.change_id, 4);
    expect(undone.status).toBe(200);
    expect(await snapshot()).toEqual(before);
  });

  it("새 이름을 그 뒤에 다른 사진에도 붙였으면, 되돌려도 그 이름은 남아야 한다", async () => {
    const { body } = await name(FACES_A, { name: "이나무" }, 4);
    await request("PATCH", "/photo-tags", { photo_ids: ["photo-01"], add_tag_ids: [body.tag.id] });

    expect((await undo(body.change_id, 4)).status).toBe(200);
    expect(await tag(body.tag.id)).toEqual(body.tag);
    expect(await photosTagged(body.tag.id)).toEqual(["photo-01"]);
  });

  it("모든 사진에 이미 그 사람이 붙어 있어도, 얼굴은 바뀌고 되돌릴 수 있어야 한다", async () => {
    await request("PATCH", "/photo-tags", { photo_ids: ["photo-25"], add_tag_ids: ["tag-mom"] });
    const { body } = await name(["face-b-1"], { tag_id: "tag-mom" }, 1);

    expect([body.change_id, body.photo_ids]).toEqual([expect.any(String), []]);
    expect((await face("face-b-1"))!.tag_id).toBe("tag-mom");
    expect((await undo(body.change_id)).status).toBe(200);
    expect((await face("face-b-1"))!.tag_id).toBeNull();
    expect(await photosTagged("tag-mom")).toContain("photo-25");
  });

  it("장 수가 다르거나, 이미 이름이 붙은 얼굴이 섞이거나, 같은 이름의 사람이 있을 때, 아무것도 바꾸지 않아야 한다", async () => {
    const before = await snapshot();

    expect(await name(FACES_A, { name: "이나무" }, 3)).toEqual({
      status: 409,
      body: { error: "confirmation_required", target_count: 4 },
    });
    expect(await name(FACES_A, { name: "이나무" })).toEqual({
      status: 409,
      body: { error: "confirmation_required", target_count: 4 },
    });
    expect(await name(["face-a-1", "face-mom-2"], { name: "이나무" }, 2)).toEqual({
      status: 409,
      body: { error: "faces_changed", face_ids: ["face-mom-2"] },
    });
    expect(await name(["face-none"], { name: "이나무" }, 1)).toEqual({
      status: 409,
      body: { error: "faces_changed", face_ids: ["face-none"] },
    });
    expect(await name(FACES_A, { name: " 엄마" }, 4)).toEqual({
      status: 409,
      body: { error: "tag_name_taken", tag: await tag("tag-mom") },
    });
    expect((await name(FACES_A, { tag_id: "tag-kongi" }, 4)).status).toBe(400);
    expect(await name(FACES_A, { tag_id: "tag-none" }, 4)).toEqual({
      status: 404,
      body: { error: "tag_not_found", tag_ids: ["tag-none"] },
    });
    expect((await name(FACES_A, { name: "이나무", tag_id: "tag-mom" }, 4)).status).toBe(400);
    expect(await snapshot()).toEqual(before);
  });

  it("휴지통에 있는 사진의 얼굴도, 다른 사진과 같이 이름이 붙어야 한다", async () => {
    await request("POST", "/photos/trash", { photo_ids: ["photo-29"] });
    const { body } = await name(FACES_A, { name: "이나무" }, 4);
    expect(await photosTagged(body.tag.id)).toEqual(PHOTOS_A);
  });

  it("지우는 중인 사진이 섞였을 때, 아무것도 바꾸지 않아야 한다", async () => {
    await sql("UPDATE photos SET deleted_at = '2026-01-01T00:00:00Z', purge_run_id = 'run' WHERE id = 'photo-29'");
    const before = await snapshot();
    expect(await name(FACES_A, { name: "이나무" }, 4)).toEqual({
      status: 409,
      body: { error: "photo_purging", photo_ids: ["photo-29"] },
    });
    expect(await snapshot()).toEqual(before);
  });

  it("같은 change_id로 다시 보냈을 때, 또 만들지 않고 처음 결과를 줘야 한다", async () => {
    const id = crypto.randomUUID();
    const first = await name(FACES_A, { name: "이나무" }, 4, id);
    const tagCount = await count("tags");
    const again = await name(FACES_A, { name: "이나무" }, 4, id.toUpperCase());

    expect(again.status).toBe(200);
    expect(again.body).toEqual({ ...first.body, replayed: true, undone: false, photo_tags: expect.any(Array) });
    expect(await count("tags")).toBe(tagCount);
    expect(await name(FACES_A, { name: "다른 이름" }, 4, id)).toEqual({
      status: 409,
      body: { error: "change_id_reused", change_id: id },
    });
    expect((await undo(id, 4)).status).toBe(200);
    expect((await name(FACES_A, { name: "이나무" }, 4, id)).body).toMatchObject({ replayed: true, undone: true });
  });

  it("change_id 없이 보냈을 때, 응답을 못 받으면 다시 보낼 수 없어서 거절해야 한다", async () => {
    const without = (path: string, body: Json) => request("POST", path, body);
    expect((await without("/faces/name", { face_ids: FACES_A, name: "이나무", confirmed_count: 4 })).status).toBe(400);
    expect((await without("/people/tag-mom/merge", { into: "tag-jimin", confirmed_count: 7 })).status).toBe(400);
    expect(await count("person_changes")).toBe(0);
  });

  it("이름을 붙이고 되돌릴 때마다, 얼굴과 태그 목록의 revision이 달라져야 한다", async () => {
    const faces = async () => (await request("GET", "/faces")).body.revision;
    const seen = [await faces()];
    const { body } = await name(FACES_A, { name: "이나무" }, 4);
    seen.push(await faces());
    await undo(body.change_id, 4);
    seen.push(await faces());
    expect(new Set(seen).size).toBe(3);
    expect(await revision()).toBe(seen[2]);
  });

  it("사진 변경에 쓴 change_id를 다시 썼을 때, 섞지 않고 거절해야 한다", async () => {
    const id = crypto.randomUUID();
    await request("PATCH", "/photos", { change_id: id, photos: [{ id: "photo-01", set: { favorite: true } }] });
    expect(await name(FACES_A, { name: "이나무" }, 4, id)).toEqual({
      status: 409,
      body: { error: "change_id_reused", change_id: id },
    });
  });
});

describe("이름 떼기(이 사람이 아니에요)", () => {
  it("뗐을 때, 얼굴은 이름이 없어지고 그 사람의 얼굴이 남지 않은 사진에서만 태그가 떨어져야 한다", async () => {
    const { status, body } = await unname(["face-mom-1", "face-mom-2"], "tag-mom", 2);

    expect(status).toBe(200);
    expect(body).toMatchObject({
      changed_count: 2,
      tag: await tag("tag-mom"),
      face_ids: ["face-mom-1", "face-mom-2"],
      photo_ids: ["photo-28", "photo-34"],
      merged: null,
    });
    expect(await faceTags(["face-mom-1", "face-mom-2", "face-mom-3"])).toEqual({
      "face-mom-1": null,
      "face-mom-2": null,
      "face-mom-3": "tag-mom",
    });
    expect(await photosTagged("tag-mom")).toEqual(["photo-30", "photo-36", "photo-39", "photo-40", "photo-53"]);
    expect(body.photo_tags.some(({ tag_id }: Json) => tag_id === "tag-mom")).toBe(false);
  });

  it("같은 사진에 그 사람의 다른 얼굴이 남으면, 그 사진의 태그는 남아야 한다", async () => {
    await sql(`INSERT INTO faces VALUES ('face-mom-4', 'photo-28', 'tag-mom', '{"x":0,"y":0,"width":0.1,"height":0.1}', '[]')`);
    const { body } = await unname(["face-mom-1"], "tag-mom", 1);

    expect(body).toMatchObject({ change_id: expect.any(String), changed_count: 0, photo_ids: [] });
    expect((await face("face-mom-1"))!.tag_id).toBeNull();
    expect(await photosTagged("tag-mom")).toContain("photo-28");
  });

  it("그 사람의 얼굴을 모두 떼도, 사람과 이름, 얼굴 없이 붙인 사진의 태그는 남아야 한다", async () => {
    const { body } = await unname(["face-mom-1", "face-mom-2", "face-mom-3"], "tag-mom", 3);

    expect(body.changed_count).toBe(3);
    expect(await tag("tag-mom")).toMatchObject({ id: "tag-mom", kind: "person", name: "엄마" });
    expect(await photosTagged("tag-mom")).toEqual(["photo-30", "photo-36", "photo-39", "photo-53"]);
  });

  it("되돌렸을 때, 얼굴과 사진의 태그가 떼기 전으로 돌아와야 한다", async () => {
    const before = await snapshot();
    const { body } = await unname(["face-mom-1", "face-mom-2"], "tag-mom", 2);

    expect(await undo(body.change_id, 1)).toEqual({ status: 409, body: { error: "confirmation_required", target_count: 2 } });
    expect((await undo(body.change_id, 2)).status).toBe(200);
    expect(await snapshot()).toEqual(before);
    expect((await undo(body.change_id, 2)).body).toEqual({ error: "already_undone" });
  });

  it("장 수가 다르거나, 다른 사람이나 이름 없는 얼굴이 섞이거나, 없는 사람일 때, 아무것도 바꾸지 않아야 한다", async () => {
    const before = await snapshot();

    expect(await unname(["face-mom-1", "face-mom-2"], "tag-mom", 1)).toEqual({
      status: 409,
      body: { error: "confirmation_required", target_count: 2 },
    });
    expect(await unname(["face-mom-1"], "tag-mom")).toEqual({ status: 409, body: { error: "confirmation_required", target_count: 1 } });
    expect(await unname(["face-mom-1", "face-jimin-1", "face-a-2", "face-none"], "tag-mom", 4)).toEqual({
      status: 409,
      body: { error: "faces_changed", face_ids: ["face-a-2", "face-jimin-1", "face-none"] },
    });
    expect(await unname(["face-mom-1"], "tag-none", 1)).toEqual({ status: 404, body: { error: "tag_not_found", tag_ids: ["tag-none"] } });
    expect((await unname([], "tag-mom", 0)).status).toBe(400);
    expect((await request("POST", "/faces/unname", { face_ids: ["face-mom-1"], tag_id: "tag-mom", confirmed_count: 1 })).status).toBe(400);
    expect(await snapshot()).toEqual(before);
    expect(await count("person_changes")).toBe(0);
  });

  it("휴지통에 있는 사진에서도 떼고, 지우는 중인 사진이 섞이면 아무것도 바꾸지 않아야 한다", async () => {
    await request("POST", "/photos/trash", { photo_ids: ["photo-34"] });
    expect((await unname(["face-mom-2"], "tag-mom", 1)).body.photo_ids).toEqual(["photo-34"]);

    await sql("UPDATE photos SET deleted_at = '2026-01-01T00:00:00Z', purge_run_id = 'run' WHERE id = 'photo-40'");
    const before = await snapshot();
    expect(await unname(["face-mom-3"], "tag-mom", 1)).toEqual({ status: 409, body: { error: "photo_purging", photo_ids: ["photo-40"] } });
    expect(await snapshot()).toEqual(before);
  });

  it("같은 change_id로 다시 보냈을 때, 또 바꾸지 않고 처음 결과를 줘야 한다", async () => {
    const id = crypto.randomUUID();
    const first = await unname(["face-mom-1"], "tag-mom", 1, id);
    const again = await unname(["face-mom-1"], "tag-mom", 1, id);

    expect(again).toEqual({ status: 200, body: { ...first.body, replayed: true, undone: false } });
    expect(await unname(["face-mom-2"], "tag-mom", 1, id)).toEqual({ status: 409, body: { error: "change_id_reused", change_id: id } });
  });

  it("뗀 얼굴에 그 뒤 다른 이름을 붙였으면, 되돌리지 않고 그 사진을 알려야 한다", async () => {
    const { body } = await unname(["face-mom-1"], "tag-mom", 1);
    await name(["face-mom-1"], { tag_id: "tag-jimin" }, 1);
    const before = await snapshot();

    expect(await undo(body.change_id)).toEqual({ status: 409, body: { error: "changed_later", photo_ids: ["photo-28"] } });
    expect(await snapshot()).toEqual(before);
  });

  it("뗀 사진에 그 뒤 손으로 그 사람을 다시 붙였으면, 되돌리지 않고 그 사진을 알려야 한다", async () => {
    const { body } = await unname(["face-mom-1"], "tag-mom", 1);
    await request("PATCH", "/photo-tags", { photo_ids: ["photo-28"], add_tag_ids: ["tag-mom"], confirmed_count: 1 });

    expect(await undo(body.change_id)).toEqual({ status: 409, body: { error: "changed_later", photo_ids: ["photo-28"] } });
  });

  it("뗀 뒤 그 사람이 합치기로 없어졌으면, 없는 사람을 붙이지 않고 거절해야 한다", async () => {
    const { body } = await unname(["face-mom-1", "face-mom-2"], "tag-mom", 2);
    expect((await merge("tag-mom", "tag-jimin", 5)).status).toBe(200);
    const before = await snapshot();

    expect(await undo(body.change_id, 2)).toEqual({ status: 409, body: { error: "changed_later", photo_ids: ["photo-28", "photo-34"] } });
    expect(await snapshot()).toEqual(before);
  });

  it("얼굴 100개를 뗄 때, D1이 읽는 행이 그 사람의 다른 얼굴 수와 상관없이 고른 얼굴 수에 비례해야 한다", async () => {
    // 고른 얼굴 100개는 사진 50장에 두 개씩, 고르지 않은 그 사람의 얼굴 1만 개는 다른 한 장에 둔다.
    await sql(`WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 99)
      INSERT INTO faces SELECT 'face-many-' || i, printf('photo-%02d', 2 + i / 2), 'tag-mom', '{"x":0,"y":0,"width":0.1,"height":0.1}', '[]' FROM n`);
    await sql(`WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 9999)
      INSERT INTO faces SELECT 'face-other-' || i, 'photo-01', 'tag-mom', '{"x":0,"y":0,"width":0.1,"height":0.1}', '[]' FROM n`);
    await sql(`INSERT OR IGNORE INTO photo_tags SELECT DISTINCT photo_id, 'tag-mom' FROM faces WHERE id GLOB 'face-many-*'`);
    const faceIds = Array.from({ length: 100 }, (_, i) => `face-many-${i}`);
    const { DB } = await server.env();
    const counted = countingDb(DB);
    const payload = JSON.stringify({ change_id: crypto.randomUUID(), face_ids: faceIds, tag_id: "tag-mom", confirmed_count: 50 });
    const response = await app.fetch(
      new Request("http://localhost/faces/unname", { method: "POST", headers: { "content-type": "application/json" }, body: payload }),
      { DB: counted.db, LOCAL_DEV: "1" },
    );

    expect(response.status).toBe(200);
    // 사진 50장 중 photo-28, 34, 40에는 시드의 엄마 얼굴이 남아 태그가 그대로다.
    expect(((await response.json()) as Json).changed_count).toBe(47);
    expect(payload.length).toBeLessThan(2_000);
    // 잰 값은 5,338행이다(2026-12-29). 얼굴마다 같은 사진의 얼굴을 훑으면 1만 행이 넘는다.
    expect(counted.rows()).toBeLessThan(10_000);
  });
});

/** 라우트가 D1에서 읽은 행을 모두 센다. 무료 플랜의 한도는 읽은 행으로 센다. */
function countingDb(DB: D1Database) {
  let rows = 0;
  const real = new WeakMap<object, D1PreparedStatement>();
  const add = <T extends { meta: { rows_read: number } }>(result: T) => {
    rows += result.meta.rows_read;
    return result;
  };
  const wrap = (statement: D1PreparedStatement): D1PreparedStatement => {
    const wrapped = {
      bind: (...values: unknown[]) => wrap(statement.bind(...values)),
      all: async () => add(await statement.all()),
      run: async () => add(await statement.run()),
      first: async (column?: string) => {
        const row = (add(await statement.all<Json>()).results[0] ?? null) as Json | null;
        return column === undefined || row === null ? row : row[column];
      },
    } as unknown as D1PreparedStatement;
    real.set(wrapped, statement);
    return wrapped;
  };
  const db = {
    prepare: (text: string) => wrap(DB.prepare(text)),
    batch: async (statements: D1PreparedStatement[]) => (await DB.batch(statements.map((statement) => real.get(statement)!))).map(add),
  } as unknown as D1Database;
  return { db, rows: () => rows };
}

describe("합치기", () => {
  it("합쳤을 때, 없어지는 사람의 사진과 얼굴이 남는 사람에게 가야 한다", async () => {
    const mom = await photosTagged("tag-mom");
    const jimin = await photosTagged("tag-jimin");
    const before = await revision();
    const { status, body } = await merge("tag-mom", "tag-jimin", mom.length);

    expect(status).toBe(200);
    expect(body).toMatchObject({
      change_id: expect.any(String),
      tag: await tag("tag-jimin"),
      merged: { id: "tag-mom", kind: "person", name: "엄마", status: "fixed" },
      merged_was_hidden: false,
    });
    expect(body.face_ids.sort()).toEqual(["face-mom-1", "face-mom-2", "face-mom-3"]);
    expect(body.photo_ids.sort()).toEqual(mom);
    expect(await tag("tag-mom")).toBeUndefined();
    expect(await photosTagged("tag-jimin")).toEqual([...new Set([...mom, ...jimin])].sort());
    expect(Object.values(await faceTags(body.face_ids))).toEqual(["tag-jimin", "tag-jimin", "tag-jimin"]);
    expect(await revision()).not.toBe(before);
  });

  it("되돌렸을 때, 두 사람의 이름, 얼굴, 사진이 합치기 전으로 돌아가고 함께 나온 사진에는 둘 다 붙어야 한다", async () => {
    await request("PATCH", "/photo-tags", { photo_ids: ["photo-28"], add_tag_ids: ["tag-jimin"] });
    const before = await snapshot();
    const mom = await photosTagged("tag-mom");
    const { body } = await merge("tag-mom", "tag-jimin", mom.length);
    expect(await photosTagged("tag-jimin")).toContain("photo-28");

    const undone = await undo(body.change_id, mom.length);
    expect(undone.status).toBe(200);
    const after = await snapshot();
    // 없어졌다 돌아온 사람은 목록의 맨 뒤에 온다.
    expect({ ...after, tags: after.tags.sort((a, b) => a.id.localeCompare(b.id)) }).toEqual({
      ...before,
      tags: before.tags.sort((a, b) => a.id.localeCompare(b.id)),
    });
  });

  it("숨긴 사람을 합쳤을 때, 숨긴 기록이 없어지고 되돌리면 다시 숨어야 한다", async () => {
    await setHidden("hidden_person", ["tag-mom"]);
    const was = await hidden();
    const mom = await photosTagged("tag-mom");
    const { body } = await merge("tag-mom", "tag-jimin", mom.length);

    expect(body.merged_was_hidden).toBe(true);
    expect(await hidden()).toEqual([]);
    expect((await undo(body.change_id, mom.length)).status).toBe(200);
    expect(await hidden()).toEqual(was);
  });

  it("휴지통에 있는 사진도, 다른 사진과 같이 옮겨야 한다", async () => {
    await request("POST", "/photos/trash", { photo_ids: ["photo-28"] });
    const mom = await photosTagged("tag-mom");
    await merge("tag-mom", "tag-jimin", mom.length);
    expect(await photosTagged("tag-jimin")).toContain("photo-28");
  });

  it("없어진 이름을 그 뒤에 다른 사람이 쓰면, 되돌리지 않고 그 사람을 알려야 한다", async () => {
    const mom = await photosTagged("tag-mom");
    const { body } = await merge("tag-mom", "tag-jimin", mom.length);
    await rename("tag-jimin", "엄마");
    const before = await snapshot();

    expect(await undo(body.change_id, mom.length)).toEqual({
      status: 409,
      body: { error: "tag_name_taken", tag: await tag("tag-jimin") },
    });
    expect(await snapshot()).toEqual(before);
  });

  it("그 뒤에 옮겨 간 사진의 태그를 바꿨으면, 되돌리지 않고 그 사진을 알려야 한다", async () => {
    const mom = await photosTagged("tag-mom");
    const { body } = await merge("tag-mom", "tag-jimin", mom.length);
    await untag(["photo-40"], "tag-jimin");
    const before = await snapshot();

    expect(await undo(body.change_id, mom.length)).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: ["photo-40"] },
    });
    expect(await snapshot()).toEqual(before);
  });

  it("장 수가 다르거나, 종류가 다르거나, 없는 사람일 때, 아무것도 바꾸지 않아야 한다", async () => {
    const before = await snapshot();
    const mom = (await photosTagged("tag-mom")).length;

    expect(await merge("tag-mom", "tag-jimin", mom - 1)).toEqual({
      status: 409,
      body: { error: "confirmation_required", target_count: mom },
    });
    expect((await merge("tag-mom", "tag-kongi", mom)).status).toBe(400);
    expect((await merge("tag-mom", "tag-mom", mom)).status).toBe(400);
    expect((await merge("tag-mom", "tag-sea", mom)).status).toBe(404);
    expect(await merge("tag-none", "tag-mom", 0)).toEqual({ status: 404, body: { error: "tag_not_found", tag_ids: ["tag-none"] } });
    expect(await snapshot()).toEqual(before);
  });
});

describe("다른 사람에게 얼굴이 붙지 않는지", () => {
  it("이름을 붙인 얼굴을 다른 사람과 합친 뒤 이름 붙이기를 되돌리면, 아무것도 바꾸지 않고 거절해야 한다", async () => {
    const named = (await name(FACES_A, { name: "이나무" }, 4)).body;
    const count = (await photosTagged(named.tag.id)).length;
    await merge(named.tag.id, "tag-jimin", count);
    const before = await snapshot();

    expect((await undo(named.change_id, 4)).body).toMatchObject({ error: "changed_later" });
    expect(await snapshot()).toEqual(before);
    expect(Object.values(await faceTags(FACES_A))).toEqual(FACES_A.map(() => "tag-jimin"));
  });

  it("합친 뒤에 남는 사람의 얼굴을 또 다른 사람에게 합쳤으면, 앞의 합치기를 되돌리지 않아야 한다", async () => {
    const mom = await photosTagged("tag-mom");
    const first = (await merge("tag-mom", "tag-jimin", mom.length)).body;
    const jimin = await photosTagged("tag-jimin");
    const named = (await name(["face-b-1"], { name: "민수" }, 1)).body;
    await merge("tag-jimin", named.tag.id, jimin.length);
    const before = await snapshot();

    expect((await undo(first.change_id, mom.length)).status).toBe(409);
    expect(await snapshot()).toEqual(before);
  });
});

describe("숨기기", () => {
  it("사람을 숨기고 다시 보이게 했을 때, 사진과 태그는 그대로이고 숨긴 목록만 바뀌어야 한다", async () => {
    const before = await snapshot();
    const revisions = [await revision()];

    expect((await setHidden("hidden_person", ["tag-mom", "tag-kongi"])).status).toBe(200);
    revisions.push(await revision());
    expect((await hidden()).map(({ target_id }) => target_id).sort()).toEqual(["tag-kongi", "tag-mom"]);
    const at = await hidden();
    expect((await setHidden("hidden_person", ["tag-mom"])).status).toBe(200);
    expect(await hidden()).toEqual(at);
    expect(await revision()).toBe(revisions[1]);

    expect((await setHidden("hidden_person", ["tag-mom", "tag-kongi"], false)).status).toBe(200);
    revisions.push(await revision());
    expect(await snapshot()).toEqual(before);
    expect(new Set(revisions).size).toBe(3);
  });

  it("이름 없는 얼굴을 숨겼을 때, 얼굴마다 남아야 한다", async () => {
    const { status, body } = await setHidden("hidden_face", FACES_A);
    expect(status).toBe(200);
    expect(body.dismissed_suggestions.map(({ target_id }: Json) => target_id).sort()).toEqual(FACES_A);
    expect((await hidden()).map(({ target_id }) => target_id).sort()).toEqual(FACES_A);
  });

  it("이름이 붙은 얼굴이나 없는 사람을 숨기려 할 때, 아무것도 숨기지 않아야 한다", async () => {
    expect(await setHidden("hidden_face", ["face-a-1", "face-mom-1"])).toEqual({
      status: 409,
      body: { error: "faces_changed", face_ids: ["face-mom-1"] },
    });
    expect(await setHidden("hidden_person", ["tag-mom", "tag-sea"])).toEqual({
      status: 404,
      body: { error: "tag_not_found", tag_ids: ["tag-sea"] },
    });
    expect(await hidden()).toEqual([]);
  });

  it("숨긴 얼굴에 그 뒤 이름을 붙였어도, 다시 보이게 하면 숨긴 기록이 없어져야 한다", async () => {
    await setHidden("hidden_face", FACES_A);
    const { body } = await name(FACES_A, { name: "이나무" }, 4);

    expect((await setHidden("hidden_face", FACES_A, false)).status).toBe(200);
    expect(await hidden()).toEqual([]);
    expect((await undo(body.change_id, 4)).status).toBe(200);
    expect(Object.values(await faceTags(FACES_A))).toEqual([null, null, null, null]);
    expect(await hidden()).toEqual([]);
    // 숨기기는 여전히 이름 없는 얼굴만 받는다.
    expect((await setHidden("hidden_face", ["face-mom-1"], false)).status).toBe(200);
    expect((await setHidden("hidden_face", ["face-none"], false)).status).toBe(409);
  });
});

describe("휴지통 비우기 뒤", () => {
  /** 목데이터에는 파일이 없어서 원본과 썸네일을 넣고 30일이 지난 휴지통 사진으로 만든다. */
  async function purge(ids: string[]) {
    const { DB, BUCKET } = await server.env();
    for (const id of ids) {
      const photo = (await DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>())!;
      for (const key of [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key]) await BUCKET.put(key, id);
      await DB.prepare("UPDATE photos SET deleted_at = '2026-01-01T00:00:00Z' WHERE id = ?").bind(id).run();
    }
    return purgeTrash(await server.env(), { clock: () => Date.parse("2026-12-20T00:00:00Z") });
  }

  it("숨긴 얼굴의 사진을 완전히 지웠을 때, 그 얼굴과 숨긴 기록이 남지 않아야 한다", async () => {
    await setHidden("hidden_face", ["face-b-1", "face-b-2"]);
    expect((await purge(["photo-25"])).purged_photo_ids).toEqual(["photo-25"]);

    expect(await face("face-b-1")).toBeUndefined();
    expect((await hidden()).map(({ target_id }) => target_id)).toEqual(["face-b-2"]);
    expect(await count("dismissed_suggestions", "target_id = 'face-b-1'")).toBe(0);
  });

  it("이름을 붙인 얼굴의 사진을 지운 뒤 되돌리면, 다른 사진을 바꾸지 않고 지운 사진을 알려야 한다", async () => {
    const { body } = await name(FACES_A, { name: "이나무" }, 4);
    await purge(["photo-29"]);
    const before = await snapshot();

    expect(await undo(body.change_id, 4)).toEqual({ status: 409, body: { error: "changed_later", photo_ids: ["photo-29"] } });
    expect(await snapshot()).toEqual(before);
  });
});
