import { describe, expect, it } from "vitest";
import { purgeTrash } from "../src/jobs/purgeTrash.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const rows = async (path: string): Promise<Json[]> => (await server.readAll(path)).pages.flat();
const revision = async () => (await request("GET", "/tags")).body.revision;
const sql = async (text: string) => (await server.env()).DB.prepare(text).run();
const count = async (table: string, where = "TRUE") =>
  (await server.env()).DB.prepare(`SELECT count(*) AS n FROM ${table} WHERE ${where}`).first<number>("n");

/** 30일이 지난 휴지통 사진을 완전히 지운다. 목데이터에는 파일이 없어 R2에 원본과 썸네일을 넣고 버린다(test/purge.test.ts). */
async function purgeOld(id: string) {
  const { DB, BUCKET } = await server.env();
  const photo = (await DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>())!;
  for (const key of [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key]) await BUCKET.put(key, id);
  await DB.prepare("UPDATE photos SET deleted_at = '2026-01-01T00:00:00Z', purge_run_id = NULL WHERE id = ?").bind(id).run();
  return purgeTrash(await server.env(), { clock: () => Date.parse("2026-12-20T00:00:00Z") });
}

const BOX = { x: 0.25, y: 0.1, width: 0.2, height: 0.3 };
/** 폰이 찾은 얼굴. 모델이 없을 때 벡터는 빈 배열이다. */
const found = (id: string, photo_id: string, embedding: number[] = []) => ({ id, photo_id, bbox: BOX, embedding });

/** 앱처럼 요청마다 change_id를 새로 정해 보낸다. */
const detect = (faces: Json[], change_id: string = crypto.randomUUID()) => request("POST", "/faces", { change_id, faces });

describe("얼굴 올리기", () => {
  it("올린 얼굴은, 이름 없이 GET /faces에 위치와 벡터가 그대로 나와야 한다", async () => {
    const id = crypto.randomUUID();
    const faces = [found("face-new-1", "photo-01", [0.12, -0.5, 1]), found("face-new-2", "photo-02")];

    const response = await detect(faces, id);

    const expected = faces.map(({ id, photo_id, bbox, embedding }) => ({ id, photo_id, tag_id: null, bbox, embedding }));
    expect(response).toEqual({ status: 200, body: { change_id: id, added: expected, filled: [], skipped: [], mismatched: [] } });
    const listed = await rows("/faces");
    expect(listed.filter(({ id }) => id.startsWith("face-new-"))).toEqual(expected);
  });

  it("다른 사진의 얼굴과 id가 겹쳤을 때, 그 얼굴은 덮어쓰지 않고 skipped로 알리고 새 얼굴만 더해야 한다", async () => {
    const before = (await rows("/faces")).find(({ id }) => id === "face-mom-1");

    const response = await detect([found("face-mom-1", "photo-02", [1, 1, 1]), found("face-new-1", "photo-02")]);

    expect(response.status).toBe(200);
    expect(response.body.added.map(({ id }: Json) => id)).toEqual(["face-new-1"]);
    expect(response.body.skipped).toEqual(["face-mom-1"]);
    expect((await rows("/faces")).find(({ id }) => id === "face-mom-1")).toEqual(before);
  });

  it("같은 사진에 이미 있는 얼굴이면, 200이고 덮어쓰지 않고 skipped에도 넣지 않아야 한다. 다시 계산한 결과라서다", async () => {
    const before = await rows("/faces");
    const response = await detect([found("face-mom-1", "photo-28", [5, 5])]);
    expect(response.body).toMatchObject({ added: [], skipped: [] });
    expect(await rows("/faces")).toEqual(before);
  });

  it("얼굴 100개에 512차원 벡터를 가장 긴 숫자로 채워도, 본문 한도에 걸리지 않고 200이어야 한다", async () => {
    const longest = Array.from({ length: 512 }, (_, i) => -1.2345678901234567e-300 * (i + 1));
    const faces = Array.from({ length: 100 }, (_, i) => found(`face-max-${i}`, "photo-01", longest));
    const body = JSON.stringify({ change_id: crypto.randomUUID(), faces });
    expect(body.length).toBeGreaterThan(1_000_000);

    const response = await detect(faces);

    expect(response.status).toBe(200);
    expect(response.body.added).toHaveLength(100);
    expect(response.body.added[99].embedding).toEqual(longest);
  });

  it("휴지통에 있는 사진에도, 얼굴을 더해야 한다. 복구하면 인물 탭에 다시 나와야 하기 때문이다", async () => {
    await sql("UPDATE photos SET deleted_at = '2026-12-01T00:00:00Z' WHERE id = 'photo-03'");
    const response = await detect([found("face-trashed", "photo-03")]);
    expect(response.body.added.map(({ id }: Json) => id)).toEqual(["face-trashed"]);
  });

  it("없는 사진이 하나라도 있으면, 404이고 다른 얼굴도 더하지 않고 revision도 그대로여야 한다", async () => {
    const before = { faces: await count("faces"), revision: await revision(), records: await count("person_changes") };

    const response = await detect([found("face-new-1", "photo-01"), found("face-ghost", "photo-none")]);

    expect(response).toEqual({ status: 404, body: { error: "photo_not_found", photo_ids: ["photo-none"] } });
    expect({ faces: await count("faces"), revision: await revision(), records: await count("person_changes") }).toEqual(before);
  });

  it("휴지통에서 완전히 지운 사진이면, 404여야 하고 지우는 중인 사진이면 409여야 한다", async () => {
    await sql("UPDATE photos SET deleted_at = '2026-01-01T00:00:00Z', purge_run_id = 'run' WHERE id = 'photo-04'");
    expect(await detect([found("face-new-1", "photo-04")])).toEqual({
      status: 409,
      body: { error: "photo_purging", photo_ids: ["photo-04"] },
    });

    expect((await purgeOld("photo-04")).purged_photo_ids).toEqual(["photo-04"]);
    expect(await detect([found("face-new-1", "photo-04")])).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["photo-04"] },
    });
    expect(await count("faces", "id = 'face-new-1'")).toBe(0);
  });

  it("올렸을 때, revision이 바뀌어야 한다. 앱이 받아 둔 얼굴 목록이 낡았다는 것을 알아야 하기 때문이다", async () => {
    const before = await revision();
    await detect([found("face-new-1", "photo-01")]);
    expect(await revision()).not.toBe(before);
  });
});

describe("빈 벡터 채우기", () => {
  /** 모델 없이 올라간 얼굴. 벡터가 비어 있다. */
  const empty = async (id = "face-new-1", photo = "photo-01") => {
    await detect([found(id, photo)]);
    return (await rows("/faces")).find((face) => face.id === id)!;
  };
  const face = async (id: string) => (await rows("/faces")).find((face) => face.id === id);

  it("벡터가 빈 얼굴에 같은 id로 벡터를 보냈을 때, 벡터만 채우고 filled로 알리고 revision이 바뀌어야 한다", async () => {
    const before = await empty();
    const revisionBefore = await revision();
    const id = crypto.randomUUID();

    const response = await detect([found("face-new-1", "photo-01", [0.1, 0.2, 0.3])], id);

    const filled = { ...before, embedding: [0.1, 0.2, 0.3] };
    expect(response).toEqual({ status: 200, body: { change_id: id, added: [], filled: [filled], skipped: [], mismatched: [] } });
    expect(await face("face-new-1")).toEqual(filled);
    expect(await revision()).not.toBe(revisionBefore);
  });

  it("이름을 붙이고 숨긴 얼굴을 채웠을 때, 이름과 숨김은 그대로여야 한다", async () => {
    await empty("face-new-1", "photo-01");
    await empty("face-new-2", "photo-02");
    const named = await request("POST", "/faces/name", { change_id: crypto.randomUUID(), face_ids: ["face-new-1"], name: "새사람", confirmed_count: 1 });
    expect(named.status).toBe(200);
    const hide = { kind: "hidden_face", target_ids: ["face-new-2"], hidden: true };
    expect((await request("POST", "/people/hidden", hide)).status).toBe(200);
    const hiddenBefore = await rows("/people/hidden");

    const response = await detect([found("face-new-1", "photo-01", [1, 0]), found("face-new-2", "photo-02", [0, 1])]);

    expect(response.body.filled.map(({ id }: Json) => id)).toEqual(["face-new-1", "face-new-2"]);
    expect(await face("face-new-1")).toMatchObject({ tag_id: named.body.tag.id, embedding: [1, 0] });
    expect(await face("face-new-2")).toMatchObject({ tag_id: null, embedding: [0, 1] });
    expect(await rows("/people/hidden")).toEqual(hiddenBefore);
  });

  it("벡터가 이미 찬 얼굴이면, 덮어쓰지 않고 filled에도 넣지 않아야 한다", async () => {
    await detect([found("face-new-1", "photo-01", [0.5, 0.5])]);
    const before = await rows("/faces");

    const response = await detect([found("face-new-1", "photo-01", [9, 9])]);

    expect(response.body).toMatchObject({ added: [], filled: [], skipped: [], mismatched: [] });
    expect(await rows("/faces")).toEqual(before);
  });

  it("빈 벡터 얼굴에 다시 빈 벡터를 보내면, 아무것도 바뀌지 않아야 한다", async () => {
    await empty();
    const before = await rows("/faces");

    const response = await detect([found("face-new-1", "photo-01")]);

    expect(response.body).toMatchObject({ added: [], filled: [], skipped: [], mismatched: [] });
    expect(await rows("/faces")).toEqual(before);
  });

  it("빈 벡터 얼굴과 id가 같은데 사진이 다르면, 채우지 않고 skipped로 알려야 한다. 얼굴이 다른 사진에 붙으면 안 된다", async () => {
    const before = await empty("face-new-1", "photo-01");

    const response = await detect([found("face-new-1", "photo-02", [1, 2, 3])]);

    expect(response.body).toMatchObject({ added: [], filled: [], skipped: ["face-new-1"], mismatched: [] });
    expect(await face("face-new-1")).toEqual(before);
  });

  it("같은 사진과 id인데 위치가 옆 얼굴이면, 채우지 않고 mismatched로 알려야 한다. 순번이 밀려 옆 얼굴일 수 있다", async () => {
    const before = await empty();

    const beside = { ...found("face-new-1", "photo-01", [1, 2, 3]), bbox: { ...BOX, x: BOX.x + BOX.width + 0.01 } };
    const response = await detect([beside]);

    expect(response.body).toMatchObject({ added: [], filled: [], skipped: [], mismatched: ["face-new-1"] });
    expect(await face("face-new-1")).toEqual(before);
  });

  it("반만 걸친 옆 얼굴(IoU 0.5 미만)이면, 채우지 않아야 한다", async () => {
    await empty();
    // 폭의 절반만큼 옆: 겹친 넓이 0.5, 합친 넓이 1.5라 IoU는 1/3이다.
    const half = { ...found("face-new-1", "photo-01", [1]), bbox: { ...BOX, x: BOX.x + BOX.width / 2 } };
    expect((await detect([half])).body.mismatched).toEqual(["face-new-1"]);
  });

  it("크게 찍힌 얼굴의 가장자리가 조금 움직였으면, 채우고 위치는 처음 것을 둬야 한다", async () => {
    const big = { x: 0.1, y: 0.1, width: 0.6, height: 0.7 };
    await detect([{ ...found("face-new-1", "photo-01"), bbox: big }]);
    const before = await face("face-new-1");

    // 값마다 0.03씩 움직여도 IoU는 0.8을 넘는다.
    const nudged = { ...found("face-new-1", "photo-01", [1, 2]), bbox: { x: 0.13, y: 0.07, width: 0.57, height: 0.73 } };
    const response = await detect([nudged]);

    expect(response.body).toMatchObject({ filled: [{ ...before, embedding: [1, 2] }], mismatched: [] });
  });

  it.each([
    ["키가 빠졌을 때", '{"x":0.25,"y":0.1,"width":0.2}'],
    ["값이 숫자가 아닐 때", '{"x":"0.25","y":0.1,"width":0.2,"height":0.3}'],
    ["넓이가 0일 때", '{"x":0.25,"y":0.1,"width":0,"height":0.3}'],
    ["객체가 아닐 때", "[0.25,0.1,0.2,0.3]"],
  ])("저장된 위치의 %s, 조용히 넘기지 않고 mismatched로 알려야 한다", async (_, bbox) => {
    await empty();
    await sql(`UPDATE faces SET bbox = '${bbox}' WHERE id = 'face-new-1'`);

    const response = await detect([found("face-new-1", "photo-01", [1, 2])]);

    expect(response.body).toMatchObject({ filled: [], mismatched: ["face-new-1"] });
    expect((await face("face-new-1"))!.embedding).toEqual([]);
  });

  it("새 얼굴과 채울 얼굴이 섞여 있으면, 더할 것은 added, 채울 것은 filled로 나눠야 한다", async () => {
    await empty("face-new-1", "photo-01");

    const response = await detect([found("face-new-1", "photo-01", [1]), found("face-new-2", "photo-01", [2])]);

    expect(response.body.added.map(({ id }: Json) => id)).toEqual(["face-new-2"]);
    expect(response.body.filled.map(({ id }: Json) => id)).toEqual(["face-new-1"]);
  });

  it("채운 요청을 같은 change_id로 다시 보냈을 때, 기록은 한 줄이고 처음과 같은 결과를 줘야 한다", async () => {
    await empty();
    const id = crypto.randomUUID();
    const faces = [found("face-new-1", "photo-01", [0.25, 0.75])];
    const first = await detect(faces, id);
    expect(first.body.filled).toHaveLength(1);
    const afterFirst = { faces: await rows("/faces"), revision: await revision() };

    const again = await detect(faces, id);

    expect(again).toEqual({ status: 200, body: { ...first.body, replayed: true, undone: false } });
    expect({ faces: await rows("/faces"), revision: await revision() }).toEqual(afterFirst);
    expect(await count("person_changes", `change_id = '${id}'`)).toBe(1);
  });

  it("채운 얼굴을 새 change_id로 다시 보내면, 이미 찼으니 filled가 비고 벡터는 그대로여야 한다", async () => {
    await empty();
    await detect([found("face-new-1", "photo-01", [1, 1])]);

    const response = await detect([found("face-new-1", "photo-01", [2, 2])]);

    expect(response.body.filled).toEqual([]);
    expect((await face("face-new-1"))!.embedding).toEqual([1, 1]);
  });

  it("채우기 기록이 생기기 전의 detect 기록을 다시 보내도, filled와 mismatched는 빈 배열이어야 한다", async () => {
    const id = crypto.randomUUID();
    const faces = [found("face-new-1", "photo-01")];
    await detect(faces, id);
    await sql(`UPDATE person_changes SET after_json = json_remove(after_json, '$.filled', '$.mismatched') WHERE change_id = '${id}'`);

    expect((await detect(faces, id)).body).toMatchObject({ filled: [], mismatched: [], replayed: true });
  });
});

describe("다시 보내기", () => {
  it("응답을 못 받고 같은 요청을 다시 보냈을 때, 한 번만 더하고 처음과 같은 결과를 줘야 한다", async () => {
    const id = crypto.randomUUID();
    const faces = [found("face-new-1", "photo-01", [0.5]), found("face-new-2", "photo-02"), found("face-mom-1", "photo-02")];
    const first = await detect(faces, id);
    expect(first.body.skipped).toEqual(["face-mom-1"]);
    const afterFirst = { faces: await rows("/faces"), revision: await revision() };

    const again = await detect(faces, id);

    expect(again).toEqual({ status: 200, body: { ...first.body, replayed: true, undone: false } });
    expect({ faces: await rows("/faces"), revision: await revision() }).toEqual(afterFirst);
    expect(await count("person_changes", `change_id = '${id}'`)).toBe(1);
  });

  it("같은 change_id로 다른 얼굴을 보냈을 때, 409이고 더하지 않아야 한다", async () => {
    const id = crypto.randomUUID();
    await detect([found("face-new-1", "photo-01")], id);
    expect(await detect([found("face-new-2", "photo-01")], id)).toEqual({
      status: 409,
      body: { error: "change_id_reused", change_id: id },
    });
    expect(await count("faces", "id = 'face-new-2'")).toBe(0);
  });

  it("사진의 변경에 쓴 change_id면, 409이고 더하지 않아야 한다", async () => {
    const id = crypto.randomUUID();
    const edit = { change_id: id, photos: [{ id: "photo-01", set: { favorite: true } }] };
    expect((await request("PATCH", "/photos", edit)).status).toBe(200);

    expect((await detect([found("face-new-1", "photo-01")], id)).body).toEqual({ error: "change_id_reused", change_id: id });
    expect(await count("faces", "id = 'face-new-1'")).toBe(0);
  });

  it("얼굴 올리기에 쓴 change_id는, 되돌릴 수 없어야 한다", async () => {
    const id = crypto.randomUUID();
    await detect([found("face-new-1", "photo-01")], id);
    expect(await request("POST", `/changes/${id}/undo`, {})).toEqual({
      status: 404,
      body: { error: "change_not_found", change_id: id },
    });
    expect(await count("faces", "id = 'face-new-1'")).toBe(1);
  });
});

describe("잘못된 요청", () => {
  it.each([
    ["change_id가 없을 때", { faces: [found("f", "photo-01")] }],
    ["얼굴이 없을 때", { change_id: crypto.randomUUID(), faces: [] }],
    ["같은 id가 두 번 있을 때", { change_id: crypto.randomUUID(), faces: [found("f", "photo-01"), found("f", "photo-02")] }],
    ["위치가 사진 밖일 때", { change_id: crypto.randomUUID(), faces: [{ ...found("f", "photo-01"), bbox: { ...BOX, x: -0.1 } }] }],
    ["오른쪽이 사진 밖일 때", { change_id: crypto.randomUUID(), faces: [{ ...found("f", "photo-01"), bbox: { ...BOX, x: 0.9 } }] }],
    ["아래쪽이 사진 밖일 때", { change_id: crypto.randomUUID(), faces: [{ ...found("f", "photo-01"), bbox: { ...BOX, y: 0.8 } }] }],
    ["벡터가 512개보다 길 때", { change_id: crypto.randomUUID(), faces: [found("f", "photo-01", Array(513).fill(0))] }],
    ["얼굴이 100개보다 많을 때", { change_id: crypto.randomUUID(), faces: Array.from({ length: 101 }, (_, i) => found(`f${i}`, "photo-01")) }],
    ["넓이가 0일 때", { change_id: crypto.randomUUID(), faces: [{ ...found("f", "photo-01"), bbox: { ...BOX, width: 0 } }] }],
    ["벡터가 숫자 배열이 아닐 때", { change_id: crypto.randomUUID(), faces: [{ ...found("f", "photo-01"), embedding: "[1]" }] }],
    ["이름을 함께 보낼 때", { change_id: crypto.randomUUID(), faces: [{ ...found("f", "photo-01"), tag_id: "tag-mom" }] }],
  ])("%s, 400이고 아무것도 더하지 않아야 한다", async (_, body) => {
    const before = await count("faces");
    expect((await request("POST", "/faces", body)).body.error).toBe("invalid_body");
    expect(await count("faces")).toBe(before);
  });
});

describe("휴지통 비우기", () => {
  it("올린 얼굴의 사진을 완전히 지웠을 때, 그 얼굴도 없어지고 다른 사진의 얼굴은 남아야 한다", async () => {
    await detect([found("face-new-1", "photo-05", [0.1, 0.2]), found("face-new-2", "photo-05"), found("face-new-3", "photo-06")]);

    const result = await purgeOld("photo-05");

    expect(result.purged_photo_ids).toEqual(["photo-05"]);
    expect((await rows("/faces")).filter(({ id }) => id.startsWith("face-new-")).map(({ id }) => id)).toEqual(["face-new-3"]);
  });
});

describe("저장되는 값", () => {
  type Stored = { id: string; photo_id: string; tag_id: string | null; bbox: string; embedding: string };
  const stored = async () =>
    (await (await server.env()).DB.prepare("SELECT id, photo_id, tag_id, bbox, embedding FROM faces ORDER BY rowid").all<Stored>()).results;

  it("새 얼굴, 채우기, 건너뛰기, 위치가 다른 얼굴, 이미 찬 얼굴이 섞였을 때, 저장된 글자와 순서가 정한 대로여야 한다", async () => {
    await detect([found("face-e-1", "photo-01"), found("face-e-2", "photo-02")]);
    const before = await stored();
    const other = { x: 0.7, y: 0.6, width: 0.2, height: 0.3 };

    const response = await detect([
      found("face-n-2", "photo-03", [0.5, -0.25]),
      found("face-e-1", "photo-01", [1, 2]),
      found("face-mom-1", "photo-01", [7]),
      { ...found("face-e-2", "photo-02", [3]), bbox: other },
      found("face-mom-2", "photo-34", [9]),
      { ...found("face-n-1", "photo-04"), bbox: other },
    ]);

    expect(response.body).toMatchObject({ skipped: ["face-mom-1"], mismatched: ["face-e-2"] });
    expect(response.body.added.map(({ id }: Json) => id)).toEqual(["face-n-2", "face-n-1"]);
    expect(response.body.filled.map(({ id }: Json) => id)).toEqual(["face-e-1"]);
    const box = '{"x":0.25,"y":0.1,"width":0.2,"height":0.3}';
    expect(await stored()).toStrictEqual([
      ...before.map((face) => (face.id === "face-e-1" ? { ...face, embedding: "[1,2]" } : face)),
      { id: "face-n-2", photo_id: "photo-03", tag_id: null, bbox: box, embedding: "[0.5,-0.25]" },
      { id: "face-n-1", photo_id: "photo-04", tag_id: null, bbox: '{"x":0.7,"y":0.6,"width":0.2,"height":0.3}', embedding: "[]" },
    ]);
  });
});

describe("벡터를 뺀 목록 GET /faces?embedding=0", () => {
  it("벡터 대신 있는지만 주고, 나머지 칸과 순서는 벡터를 넣은 목록과 같아야 한다", async () => {
    await detect([found("face-new-1", "photo-01"), found("face-new-2", "photo-02", [0.5])]);
    await sql("UPDATE faces SET embedding = x'00' WHERE id = 'face-a-1'");

    const full = await rows("/faces");
    const listed = await rows("/faces?embedding=0");

    expect(listed).toStrictEqual(
      full.map(({ embedding, ...face }) => ({ ...face, has_embedding: Array.isArray(embedding) && embedding.length > 0 })),
    );
    const has = (id: string) => listed.find((face) => face.id === id)!.has_embedding;
    expect([has("face-new-1"), has("face-new-2"), has("face-a-1"), has("face-mom-1")]).toEqual([false, true, false, true]);
    expect(full.find(({ id }) => id === "face-a-1")!.embedding).toBeNull();
  });

  it("embedding이 1이거나 없으면 지금처럼 벡터를 넣어 줘야 한다", async () => {
    expect((await request("GET", "/faces?embedding=1")).body).toStrictEqual((await request("GET", "/faces")).body);
    expect((await request("GET", "/faces")).body.items[0].embedding).toEqual([0.9, 0.1, 0]);
  });

  it("두 모양의 cursor를 서로 이어 쓸 수 있어야 한다", async () => {
    await sql(`INSERT INTO faces (id, photo_id, tag_id, bbox, embedding)
      WITH RECURSIVE s(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 1000)
      SELECT 'face-many-' || n, 'photo-01', NULL, '{"x":0,"y":0,"width":0.1,"height":0.1}', '[1]' FROM s`);
    const first = (await request("GET", "/faces?embedding=0")).body;

    const rest = (await request("GET", `/faces?${new URLSearchParams({ cursor: first.next_cursor })}`)).body;

    // 시드의 얼굴 11개와 face-many-1~989가 첫 장(1,000개)이다.
    expect(first.items.at(-1)).toMatchObject({ id: "face-many-989", has_embedding: true });
    expect(rest.items).toStrictEqual(
      Array.from({ length: 11 }, (_, i) => ({ ...rest.items[i], id: `face-many-${990 + i}`, embedding: [1] })),
    );
    expect(rest.next_cursor).toBeNull();
  });

  it("embedding이 0이나 1이 아니면 400이어야 한다", async () => {
    expect(await request("GET", "/faces?embedding=false")).toEqual({ status: 400, body: { error: "invalid_query", embedding: "false" } });
  });
});

describe("벡터 받기 POST /faces/embeddings", () => {
  const embeddings = (ids: unknown) => request("POST", "/faces/embeddings", { ids });

  it("요청의 순서로 벡터를 주고, 없는 id는 missing에 담아야 한다", async () => {
    await detect([found("face-new-1", "photo-01")]);
    await sql("UPDATE faces SET embedding = x'00' WHERE id = 'face-a-1'");

    expect(await embeddings(["face-jimin-1", "face-gone", "face-new-1", "face-a-1", "face-mom-1"])).toEqual({
      status: 200,
      body: {
        items: [
          { id: "face-jimin-1", embedding: [0.1, 0.9, 0] },
          { id: "face-new-1", embedding: [] },
          { id: "face-a-1", embedding: null },
          { id: "face-mom-1", embedding: [0.9, 0.1, 0] },
        ],
        missing: ["face-gone"],
      },
    });
  });

  it("벡터는 GET /faces와 같아야 하고, 아무것도 바꾸지 않아야 한다", async () => {
    const full = await rows("/faces");
    const before = { revision: await revision(), records: await count("person_changes") };

    const { body } = await embeddings(full.map(({ id }) => id));

    expect(body).toStrictEqual({ items: full.map(({ id, embedding }) => ({ id, embedding })), missing: [] });
    expect({ revision: await revision(), records: await count("person_changes") }).toEqual(before);
  });

  it("id가 1,000개면 받아야 한다", async () => {
    const ids = Array.from({ length: 1000 }, (_, i) => `face-x-${i}`);
    expect((await embeddings(ids)).body).toStrictEqual({ items: [], missing: ids });
  });

  it.each([
    ["id가 없을 때", []],
    ["같은 id가 두 번 있을 때", ["face-mom-1", "face-mom-1"]],
    ["1,000개보다 많을 때", Array.from({ length: 1001 }, (_, i) => `face-x-${i}`)],
    ["빈 id가 있을 때", [""]],
    ["id가 글자가 아닐 때", [1]],
  ])("%s, 400이어야 한다", async (_, ids) => {
    expect((await embeddings(ids)).body.error).toBe("invalid_body");
  });

  it("모르는 칸이 있으면 400이어야 한다", async () => {
    expect((await request("POST", "/faces/embeddings", { ids: ["face-mom-1"], embedding: true })).body.error).toBe("invalid_body");
  });
});
