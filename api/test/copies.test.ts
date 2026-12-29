import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { purgeTrash } from "../src/jobs/purgeTrash.ts";
import { MAX_PAIRS } from "../src/routes/copies.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

beforeEach(() => void vi.spyOn(console, "error").mockImplementation(() => {}));
afterEach(() => void vi.restoreAllMocks());

const pair = (a: string, b: string, distance = 0.05) => ({ photo_ids: [a, b], distance });
const send = (pairs: Json[], method = 1) => request("POST", "/copy-pairs", { method, pairs });
/** 묶음마다 사진 id와 짝의 이름만. */
async function groups(minMethod = 1) {
  const { status, body } = await request("GET", `/copy-groups?min_method=${minMethod}`);
  expect(status).toBe(200);
  expect(body.truncated).toBe(false);
  return (body.groups as Json[]).map(({ photo_ids, pairs }) => ({ photo_ids, pairs: pairs.map(({ target_id }: Json) => target_id) }));
}
const sql = async (text: string, ...params: unknown[]) => (await server.env()).DB.prepare(text).bind(...params).run();
const revision = async () => (await request("GET", "/tags")).body.revision as string;
const dismiss = (target_id: string) => request("POST", "/cleanup/dismissed", { kind: "copy_pair", target_id });
const undismiss = (target_id: string) => request("POST", "/cleanup/dismissed/remove", { kind: "copy_pair", target_id });
const trash = (photo_ids: string[]) => request("POST", "/photos/trash", { photo_ids, confirmed_count: photo_ids.length });

describe("POST /copy-pairs와 GET /copy-groups", () => {
  it("짝을 올렸을 때, 순서와 상관없이 한 줄로 남고 정리 탭 묶음에 보여야 한다. 기록과 revision은 그대로여야 한다", async () => {
    const before = await revision();
    const sent = await send([pair("photo-02", "photo-01", 0.12)]);
    expect(sent).toEqual({ status: 200, body: { written: 1, skipped_photo_ids: [] } });

    const { body } = await request("GET", "/copy-groups?min_method=1");
    expect(body.groups).toEqual([
      {
        photo_ids: ["photo-01", "photo-02"],
        pairs: [{ photo_a: "photo-01", photo_b: "photo-02", method: 1, distance: 0.12, target_id: "photo-01 photo-02" }],
      },
    ]);
    expect(await revision()).toBe(before);
  });

  it("A와 B, B와 C를 따로 올렸을 때, A와 C가 짝이 아니어도 셋이 한 묶음이고 짝은 두 개여야 한다", async () => {
    await send([pair("photo-01", "photo-02")]);
    await send([pair("photo-03", "photo-02")]);
    await send([pair("photo-10", "photo-11")]);

    expect(await groups()).toEqual([
      { photo_ids: ["photo-01", "photo-02", "photo-03"], pairs: ["photo-01 photo-02", "photo-02 photo-03"] },
      { photo_ids: ["photo-10", "photo-11"], pairs: ["photo-10 photo-11"] },
    ]);
  });

  it("같은 짝을 다시 보냈을 때, 줄이 늘지 않아야 한다. 나눠 보내거나 다시 보내도 결과가 같다", async () => {
    await send([pair("photo-01", "photo-02")]);
    await send([pair("photo-02", "photo-01")]);
    const count = await (await server.env()).DB.prepare("SELECT count(*) AS n FROM copy_pairs").first<Json>();
    expect(count!.n).toBe(1);
  });

  it("자동 묶음을 다시 올려도 사본 짝이 남고, 사본 짝을 올려도 비슷한 사진 묶음이 그대로여야 한다", async () => {
    const similarBefore = (await server.readAll("/similar-members")).pages.flat();
    await send([pair("photo-01", "photo-30")]);
    expect((await server.readAll("/similar-members")).pages.flat()).toEqual(similarBefore);

    const auto = await request("POST", "/similar-groups", {
      change_id: crypto.randomUUID(),
      photo_ids: ["photo-01", "photo-02"],
      groups: [{ members: [{ photo_id: "photo-01", distance: 0, keep: true }, { photo_id: "photo-02", distance: 0.1, keep: false }] }],
    });
    expect(auto.status).toBe(200);
    // photo-01은 자동 묶음과 사본 짝에 함께 들 수 있다.
    expect(await groups()).toEqual([{ photo_ids: ["photo-01", "photo-30"], pairs: ["photo-01 photo-30"] }]);
  });

  it("두 장이 이미 같은 비슷한 사진 묶음에 있으면 사본으로 보이지 않고, 묶음에서 빼면 다시 보여야 한다", async () => {
    // 시드의 group-1(photo-45~49)
    await send([pair("photo-45", "photo-47")]);
    expect(await groups()).toEqual([]);

    const removed = await request("POST", "/similar-groups/group-1/members/remove", { change_id: crypto.randomUUID(), photo_id: "photo-47" });
    expect(removed.status).toBe(200);
    expect(await groups()).toEqual([{ photo_ids: ["photo-45", "photo-47"], pairs: ["photo-45 photo-47"] }]);
  });

  it("RAW와 JPEG처럼 묶음 번호가 같은 두 장은 사본으로 보이지 않아야 한다", async () => {
    await sql("UPDATE photos SET bundle_id = 'bundle-x' WHERE id IN ('photo-01', 'photo-02')");
    await send([pair("photo-01", "photo-02"), pair("photo-01", "photo-03")]);
    expect(await groups()).toEqual([{ photo_ids: ["photo-01", "photo-03"], pairs: ["photo-01 photo-03"] }]);
  });

  it("휴지통에 보낸 사진의 짝은 빠지고, 복구하거나 되돌리면 다시 보여야 한다", async () => {
    await send([pair("photo-01", "photo-02")]);
    const trashed = await trash(["photo-02"]);
    expect(trashed.status).toBe(200);
    expect(await groups()).toEqual([]);
    // 휴지통에 있는 사진의 짝도 받아 둔다.
    expect((await send([pair("photo-02", "photo-03")])).body).toEqual({ written: 1, skipped_photo_ids: [] });

    expect((await request("POST", `/changes/${trashed.body.change_id}/undo`, {})).status).toBe(200);
    expect(await groups()).toEqual([{ photo_ids: ["photo-01", "photo-02", "photo-03"], pairs: ["photo-01 photo-02", "photo-02 photo-03"] }]);
  });
});

describe("찾는 방법의 번호", () => {
  it("옛 번호로 늦게 온 결과는 새 번호의 짝을 덮지 않아야 한다", async () => {
    await send([pair("photo-01", "photo-02", 0.1)], 2);
    expect((await send([pair("photo-01", "photo-02", 0.3)], 1)).body.written).toBe(0);
    const { body } = await request("GET", "/copy-groups?min_method=1");
    expect(body.groups[0].pairs[0]).toMatchObject({ method: 2, distance: 0.1 });
  });

  it("새 번호로 다시 올린 뒤 min_method를 올리면, 새 번호가 찾지 못한 옛 짝만 빠져야 한다", async () => {
    await send([pair("photo-01", "photo-02"), pair("photo-03", "photo-04")], 1);
    await send([pair("photo-01", "photo-02")], 2);

    // 다 올리기 전에는 옛 번호까지 읽어 묶음이 반쯤 비지 않는다.
    expect((await groups(1)).map(({ photo_ids }) => photo_ids)).toEqual([
      ["photo-01", "photo-02"],
      ["photo-03", "photo-04"],
    ]);
    expect((await groups(2)).map(({ photo_ids }) => photo_ids)).toEqual([["photo-01", "photo-02"]]);
  });
});

describe("다시 추천 안 함", () => {
  it("짝을 다시 추천 안 함으로 하면 빠지고, 새 번호로 다시 찾아도 되살아나지 않아야 한다", async () => {
    await send([pair("photo-01", "photo-02")]);
    const dismissed = await dismiss("photo-01 photo-02");
    expect(dismissed.status).toBe(200);
    expect(await groups()).toEqual([]);

    await send([pair("photo-02", "photo-01")], 2);
    expect(await groups(2)).toEqual([]);

    const listed = (await server.readAll("/cleanup/dismissed")).pages.flat();
    expect(listed).toContainEqual(expect.objectContaining({ kind: "copy_pair", target_id: "photo-01 photo-02" }));

    expect((await undismiss("photo-01 photo-02")).status).toBe(200);
    expect(await groups(2)).toEqual([{ photo_ids: ["photo-01", "photo-02"], pairs: ["photo-01 photo-02"] }]);
  });

  it("셋 중 한 짝만 다시 추천 안 함으로 하면, 남은 짝만으로 묶음을 다시 이어야 한다", async () => {
    await send([pair("photo-01", "photo-02"), pair("photo-02", "photo-03")]);
    await dismiss("photo-02 photo-03");
    expect(await groups()).toEqual([{ photo_ids: ["photo-01", "photo-02"], pairs: ["photo-01 photo-02"] }]);
  });

  it("없는 짝이나 모양이 틀린 이름이면 404 copy_pair_not_found여야 한다", async () => {
    for (const target_id of ["photo-01 photo-02", "photo-02 photo-01", "photo-01"]) {
      expect(await dismiss(target_id)).toEqual({ status: 404, body: { error: "copy_pair_not_found", target_ids: [target_id] } });
    }
  });

  it("다시 추천 안 함은 /sync에도 실려야 한다", async () => {
    await send([pair("photo-01", "photo-02")]);
    const { body: start } = await request("GET", "/sync");
    await dismiss("photo-01 photo-02");
    const { body } = await request("GET", `/sync?since=${start.token}`);
    expect(body.dismissed_suggestions).toContainEqual(expect.objectContaining({ kind: "copy_pair", target_id: "photo-01 photo-02" }));
    // 짝을 올리는 것은 기록을 남기지 않아 /sync가 바뀐 것으로 보지 않는다.
    const { body: after } = await request("GET", "/sync");
    await send([pair("photo-05", "photo-06")]);
    const quiet = await request("GET", `/sync?since=${after.token}`);
    expect(quiet.body.similar).toBeNull();
    expect(quiet.body.photos).toEqual([]);
  });
});

describe("완전히 지운 사진", () => {
  const LONG_AGO = "2026-01-01T00:00:00Z";
  const NOW = Date.parse("2026-12-20T00:00:00Z");

  async function purge(ids: string[]) {
    const { DB, BUCKET } = await server.env();
    for (const id of ids) {
      const photo = (await DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>())!;
      for (const key of [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key]) await BUCKET.put(key, id);
      await DB.prepare("UPDATE photos SET deleted_at = ? WHERE id = ?").bind(LONG_AGO, id).run();
    }
    const result = await purgeTrash(await server.env(), { clock: () => NOW });
    expect(result.purged_photo_ids.sort()).toEqual([...ids].sort());
  }

  it("짝이 있는 사진도 휴지통 비우기가 막히지 않고, 그 짝과 다시 추천 안 함은 읽을 때 빠져야 한다", async () => {
    await send([pair("photo-01", "photo-02"), pair("photo-02", "photo-03")]);
    await dismiss("photo-01 photo-02");

    await purge(["photo-02"]);

    expect(await groups()).toEqual([]);
    const listed = (await server.readAll("/cleanup/dismissed")).pages.flat();
    expect(listed.filter(({ kind }) => kind === "copy_pair")).toEqual([]);
    expect(await send([pair("photo-02", "photo-04"), pair("photo-03", "photo-04")])).toEqual({
      status: 200,
      body: { written: 1, skipped_photo_ids: ["photo-02"] },
    });
  });
});

describe("요청 확인", () => {
  it.each([
    ["같은 사진끼리", { method: 1, pairs: [pair("photo-01", "photo-01")] }],
    ["같은 짝이 두 번", { method: 1, pairs: [pair("photo-01", "photo-02"), pair("photo-02", "photo-01")] }],
    ["번호가 0", { method: 0, pairs: [pair("photo-01", "photo-02")] }],
    ["거리가 음수", { method: 1, pairs: [pair("photo-01", "photo-02", -1)] }],
    ["짝이 너무 많음", { method: 1, pairs: Array.from({ length: MAX_PAIRS + 1 }, (_, i) => pair(`a-${i}`, `b-${i}`)) }],
  ])("%s이면 400 invalid_body여야 한다", async (_, body) => {
    expect((await request("POST", "/copy-pairs", body)).body.error).toBe("invalid_body");
  });

  it.each(["", "min_method=0", "min_method=abc", "min_method=1.5"])("주소가 %s이면 400 invalid_query여야 한다", async (query) => {
    expect((await request("GET", `/copy-groups?${query}`)).body.error).toBe("invalid_query");
  });
});
