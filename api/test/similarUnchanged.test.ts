import { describe, expect, it } from "vitest";
import app from "../src/index.ts";
import { bindUsed } from "../src/similar.ts";
import { legacyReplaceAutoGroups } from "./similarLegacy.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

type Member = { photo_id: string; distance: number; keep: boolean };
type Group = { members: Member[] };
/** 첫 장이 남길 사진인 묶음. */
const group = (...ids: string[]): Group => ({
  members: ids.map((photo_id, index) => ({ photo_id, distance: index === 0 ? 0 : 0.1 * index, keep: index === 0 })),
});
const photos = (from: number, to: number) => Array.from({ length: to - from + 1 }, (_, k) => `photo-${String(from + k).padStart(2, "0")}`);

/** 묶음의 모양. id는 빼고 구성원(사진, 거리, 남길 사진인지), 대표, 펼침, origin만 본다. */
async function shape() {
  const groups = (await server.readAll("/similar-groups")).pages.flat();
  const members = (await server.readAll("/similar-members")).pages.flat();
  return groups
    .map(({ id, stacked, cover_photo_id, origin }) => ({
      stacked,
      cover_photo_id,
      origin,
      members: members
        .filter(({ group_id }) => group_id === id)
        .map(({ photo_id, distance, keep }) => `${photo_id}:${distance}:${keep}`)
        .sort(),
    }))
    .sort((a, b) => a.members[0]!.localeCompare(b.members[0]!));
}
async function groupIdOf(photoId: string) {
  const members = (await server.readAll("/similar-members")).pages.flat();
  return members.find(({ photo_id }) => photo_id === photoId)!.group_id as string;
}
const ids = async () => (await server.readAll("/similar-groups")).pages.flat().map(({ id }) => id as string).sort();

/** 지금 코드는 라우트로, 고치기 전 코드는 같은 값을 넣은 문장을 바로 실행한다. 답의 `skipped_photo_ids`를 같은 모양으로 준다. */
type Upload = (photoIds: string[], groups: Group[]) => Promise<string[]>;
const current: Upload = async (photo_ids, groups) => {
  const { status, body } = await request("POST", "/similar-groups", { change_id: crypto.randomUUID(), photo_ids, groups });
  expect(status).toBe(200);
  return (body.skipped_photo_ids ?? []).sort();
};
const legacy: Upload = async (photoIds, groups) => {
  const { DB } = await server.env();
  const changeId = crypto.randomUUID();
  const withIds = JSON.stringify(groups.map((one) => ({ id: crypto.randomUUID(), ...one })));
  const params = [changeId, withIds, JSON.stringify(photoIds), new Date().toISOString()];
  await DB.batch(legacyReplaceAutoGroups("1").map((sql) => bindUsed(DB, sql, params)));
  const row = await DB.prepare("SELECT after_json ->> '$.skipped' AS skipped FROM person_changes WHERE change_id = ?").bind(changeId).first<{ skipped: string | null }>();
  return (JSON.parse(row!.skipped ?? "[]") as string[]).sort();
};

/**
 * 폰의 다시 올리기 사이에 사용자가 묶고, 풀고, 다시 추천 안 함으로 하고, 휴지통에 보내고, 되돌린다.
 * 단계마다 묶음의 모양과 답을 남긴다. 고치기 전 코드와 지금 코드가 같은 기록을 내야 한다.
 */
async function scenario(upload: Upload) {
  const log: Json[] = [];
  const note = async (step: string, extra: Json = {}) => log.push({ step, ...extra, shape: await shape() });
  const scope = [...photos(1, 20)];

  const first = [group("photo-01", "photo-02", "photo-03"), group("photo-04", "photo-05"), group("photo-06", "photo-07", "photo-08"), group("photo-10", "photo-11")];
  await note("처음 올리기", { skipped: await upload(scope, first) });

  const manual = await request("POST", "/similar-groups/manual", { change_id: crypto.randomUUID(), photo_ids: ["photo-09", "photo-12"], cover_photo_id: "photo-09" });
  const unstack = await request("PATCH", `/similar-groups/${await groupIdOf("photo-04")}`, { change_id: crypto.randomUUID(), stacked: false });
  const dismiss = await request("POST", "/cleanup/dismissed", { kind: "similar_group", target_id: await groupIdOf("photo-06") });
  const trashId = crypto.randomUUID();
  const trash = await request("POST", "/photos/trash", { change_id: trashId, photo_ids: ["photo-02"], confirmed_count: 1 });
  await note("사용자가 묶고 풀고 다시 추천 안 함, 휴지통", { statuses: [manual.status, unstack.status, dismiss.status, trash.status] });

  // 같은 계산을 다시 올린다. 휴지통 사진이 든 묶음, 손댄 묶음, 다시 추천 안 함 묶음, 그대로인 묶음, 직접 묶은 사진이 섞였다.
  const again = [...first, group("photo-13", "photo-14"), group("photo-09", "photo-12")];
  await note("같은 계산 다시", { skipped: await upload(scope, again) });

  const undoManual = await request("POST", `/changes/${manual.body.change_id}/undo`, {});
  const undoTrash = await request("POST", `/changes/${trashId}/undo`, { confirmed_count: 1 });
  await note("직접 묶기와 휴지통 되돌리기", { statuses: [undoManual.status, undoManual.body.error ?? null, undoTrash.status] });

  // 되살린 사진이 들고, 거리가 바뀌고, 새 묶음이 생긴다.
  const changed = [
    group("photo-01", "photo-02", "photo-03"),
    { members: [{ photo_id: "photo-13", distance: 0, keep: true }, { photo_id: "photo-14", distance: 0.05, keep: false }] },
    group("photo-10", "photo-11"),
    group("photo-15", "photo-16", "photo-17"),
    group("photo-09", "photo-12"),
  ];
  await note("바뀐 계산", { skipped: await upload(scope, changed) });

  const removed = await request("POST", `/similar-groups/${await groupIdOf("photo-15")}/members/remove`, { change_id: crypto.randomUUID(), photo_id: "photo-17" });
  await note("한 장 빼기", { status: removed.status });
  await note("뺀 뒤 같은 계산", { skipped: await upload(scope, changed) });
  const undoRemove = await request("POST", `/changes/${removed.body.change_id}/undo`, {});
  await note("한 장 빼기 되돌리기", { status: undoRemove.status, error: undoRemove.body.error ?? null });

  await note("같은 계산 한 번 더", { skipped: await upload(scope, changed) });
  // 남길 사진만 바뀐 묶음과, 한 장이 줄어 대표가 휴지통으로 간 묶음.
  await request("POST", "/photos/trash", { change_id: crypto.randomUUID(), photo_ids: ["photo-10"], confirmed_count: 1 });
  const keepMoved = [group("photo-03", "photo-01", "photo-02"), group("photo-10", "photo-11"), group("photo-15", "photo-16")];
  await note("남길 사진 바뀜, 대표가 휴지통", { skipped: await upload(scope, keepMoved) });
  return log;
}

const logs: Record<"legacy" | "current", Json[]> = { legacy: [], current: [] };

describe("바뀌지 않은 비슷한 묶음은 다시 쓰지 않기", () => {
  it("고치기 전 코드로 시나리오를 돌린다", async () => {
    logs.legacy = await scenario(legacy);
  });

  it("지금 코드로 같은 시나리오를 돌렸을 때, 단계마다 묶음의 모양과 답이 고치기 전과 같아야 한다", async () => {
    logs.current = await scenario(current);
    expect(logs.legacy.length).toBeGreaterThan(0);
    expect(logs.current).toEqual(logs.legacy);
  });

  it("같은 계산을 다시 올렸을 때, 묶음의 id가 그대로이고 기록과 답에 묶음이 없어야 한다", async () => {
    const scope = photos(1, 10);
    const groups = [group("photo-01", "photo-02"), group("photo-03", "photo-04", "photo-05")];
    await current(scope, groups);
    const before = await ids();
    const { DB } = await server.env();
    const token = (await request("GET", "/sync")).body.token as string;

    const { body } = await request("POST", "/similar-groups", { change_id: crypto.randomUUID(), photo_ids: scope, groups });

    expect(await ids()).toEqual(before);
    expect(body).toMatchObject({ similar_groups: [], similar_members: [], removed_group_ids: [] });
    const record = await DB.prepare("SELECT before_json, after_json FROM person_changes WHERE change_id = ?").bind(body.change_id).first<Json>();
    expect(JSON.parse(record!.before_json)).toEqual({ similar_groups: {}, similar_members: {} });
    expect(JSON.parse(record!.after_json)).toMatchObject({ similar_groups: {}, similar_members: {} });
    const synced = (await request("GET", `/sync?${new URLSearchParams({ since: token })}`)).body;
    expect(synced.similar_groups ?? []).toEqual([]);
    expect(synced.similar_members ?? []).toEqual([]);
  });

  it("바뀐 것이 없는 요청을 같은 change_id로 다시 보냈을 때, 다시 쓰지 않고 처음 답을 돌려줘야 한다", async () => {
    const scope = photos(1, 5);
    const groups = [group("photo-01", "photo-02")];
    await current(scope, groups);
    const change_id = crypto.randomUUID();
    const first = await request("POST", "/similar-groups", { change_id, photo_ids: scope, groups });
    const again = await request("POST", "/similar-groups", { change_id, photo_ids: scope, groups });

    expect(again).toEqual({ status: 200, body: { ...first.body, replayed: true, undone: false } });
  });

  it("한 묶음만 바뀌었을 때, 그 묶음만 지우고 새로 써야 한다. 나머지 묶음의 id는 그대로다", async () => {
    const scope = photos(1, 10);
    await current(scope, [group("photo-01", "photo-02"), group("photo-03", "photo-04"), group("photo-05", "photo-06")]);
    const kept = [await groupIdOf("photo-01"), await groupIdOf("photo-05")];
    const old = await groupIdOf("photo-03");

    const { body } = await request("POST", "/similar-groups", {
      change_id: crypto.randomUUID(),
      photo_ids: scope,
      groups: [group("photo-01", "photo-02"), group("photo-03", "photo-04", "photo-07"), group("photo-05", "photo-06")],
    });

    expect(body.removed_group_ids).toEqual([old]);
    expect(body.similar_groups.map(({ cover_photo_id }: Json) => cover_photo_id)).toEqual(["photo-03"]);
    expect([await groupIdOf("photo-01"), await groupIdOf("photo-05")]).toEqual(kept);
  });
});

describe("바꿀 묶음 찾기의 읽은 행", () => {
  it("요청의 사진으로 색인을 타서, 묶음이 많아도 요청 하나가 읽는 행이 사진 수에 비례해야 한다", async () => {
    const { DB } = await server.env();
    // 다른 사진 1,000장에 자동 묶음 500개를 만든다. 요청에는 들지 않는다.
    await DB.prepare(
      `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1000)
       INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
         favorite, taken_at_original, tz_offset, source, file_name, imported_at)
       SELECT 'bulk-' || i, folder_id, 'bulk-' || i, 'o/bulk-' || i, 's/bulk-' || i, 'l/bulk-' || i, mime, bytes, width, height, kind,
         favorite, taken_at_original, tz_offset, source, file_name, imported_at
       FROM n, photos p WHERE p.id = 'photo-01'`,
    ).run();
    const many = Array.from({ length: 500 }, (_, k) => group(`bulk-${2 * k + 1}`, `bulk-${2 * k + 2}`));
    await current(Array.from({ length: 1000 }, (_, k) => `bulk-${k + 1}`), many);

    let rowsRead = 0;
    const counting = {
      prepare: (text: string) => DB.prepare(text),
      batch: async (statements: D1PreparedStatement[]) => {
        const results = await DB.batch(statements);
        for (const { meta } of results) rowsRead += meta.rows_read;
        return results;
      },
    };
    const response = await app.fetch(
      new Request("http://localhost/similar-groups", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ change_id: crypto.randomUUID(), photo_ids: photos(1, 20), groups: [group("photo-01", "photo-02")] }),
      }),
      { DB: counting, LOCAL_DEV: "1" },
    );

    expect(response.status).toBe(200);
    // 묶음마다 요청의 사진을 훑으면 구성원 1,000 × 사진 20으로 2만 행을 넘는다.
    expect(rowsRead).toBeLessThan(3_000);
  });

  it("다시 추천 안 함 묶음 300개를 다시 보냈을 때, 묶음마다 요청을 다시 훑지 않아야 한다", async () => {
    const { DB } = await server.env();
    await DB.prepare(
      `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 601)
       INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
         favorite, taken_at_original, tz_offset, source, file_name, imported_at)
       SELECT 'bulk-' || i, folder_id, 'bulk-' || i, 'o/bulk-' || i, 's/bulk-' || i, 'l/bulk-' || i, mime, bytes, width, height, kind,
         favorite, taken_at_original, tz_offset, source, file_name, imported_at
       FROM n, photos p WHERE p.id = 'photo-01'`,
    ).run();
    const scope = Array.from({ length: 600 }, (_, k) => `bulk-${k + 1}`);
    const many = Array.from({ length: 300 }, (_, k) => group(`bulk-${2 * k + 1}`, `bulk-${2 * k + 2}`));
    await current(scope, many);
    await DB.prepare(
      `INSERT INTO dismissed_suggestions (kind, target_id, dismissed_at) SELECT 'similar_group', id, '2026-12-30T00:00:00Z' FROM similar_groups`,
    ).run();
    // 한 장은 다시 추천 안 함 뒤에 가져왔고 첫 묶음과 새로 묶인다.
    await DB.prepare("UPDATE photos SET imported_at = '2999-01-01T00:00:00Z' WHERE id = 'bulk-601'").run();

    let rowsRead = 0;
    const counting = {
      prepare: (text: string) => DB.prepare(text),
      batch: async (statements: D1PreparedStatement[]) => {
        const results = await DB.batch(statements);
        for (const { meta } of results) rowsRead += meta.rows_read;
        return results;
      },
    };
    const response = await app.fetch(
      new Request("http://localhost/similar-groups", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          change_id: crypto.randomUUID(),
          photo_ids: [...scope, "bulk-601"],
          groups: [group("bulk-1", "bulk-2", "bulk-601"), ...many.slice(1)],
        }),
      }),
      { DB: counting, LOCAL_DEV: "1" },
    );

    expect(response.status).toBe(200);
    expect((await response.json()) as Json).toMatchObject({ removed_group_ids: [expect.any(String)] });
    // 지금은 13만 행쯤이다. 대부분 넣지 못한 사진을 세는 마지막 문장이다. 묶음마다 요청을 훑으면 230만 행을 넘는다.
    expect(rowsRead).toBeLessThan(200_000);
  });
});
