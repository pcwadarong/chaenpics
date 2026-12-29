import { createHash } from "node:crypto";
import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { afterAll, describe, expect, it, type RunnerTask } from "vitest";
import { purgeTrash } from "../src/jobs/purgeTrash.ts";
import { readSync } from "../src/routes/sync.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const rows = async (path: string): Promise<Json[]> => (await server.readAll(path)).pages.flat();
const sql = async (text: string, ...values: unknown[]) =>
  (await server.env()).DB.prepare(text)
    .bind(...values)
    .run();
const sync = async (since?: string) =>
  (await request("GET", since === undefined ? "/sync" : `/sync?${new URLSearchParams({ since })}`)).body;

const DAY = 24 * 60 * 60 * 1000;
const utc = (time: number) => new Date(time).toISOString().replace(/\.\d{3}Z$/, "Z");

/** 목록마다 같은 순서로 맞춘다. 앱은 순서가 아니라 id로 읽는다. */
const sorted = (list: Json[]) => list.map((row) => JSON.stringify(row)).sort();
const normalize = (state: State) => Object.fromEntries(Object.entries(state).map(([name, list]) => [name, sorted(list)]));

type State = Record<
  | "photos"
  | "photo_tags"
  | "memos"
  | "links"
  | "faces"
  | "similar_groups"
  | "similar_members"
  | "tags"
  | "folders"
  | "trashed_folders"
  | "dismissed",
  Json[]
>;

/** 앱이 전체 받기로 들고 있게 되는 값. 휴지통의 사진은 `/sync`와 같은 모양으로 비우기 상태를 뺀다. 얼굴은 앱처럼 벡터를 뺀 목록으로 받는다. */
async function fullState(): Promise<State> {
  const trash = (await rows("/photos/trash")).map(({ purge_requested_at, purge_after, purge_error, purging, ...photo }) => photo);
  return {
    photos: [...(await rows("/photos")), ...trash],
    photo_tags: await rows("/photo-tags"),
    memos: await rows("/memos"),
    links: await rows("/links"),
    faces: await rows("/faces?embedding=0"),
    similar_groups: await rows("/similar-groups"),
    similar_members: await rows("/similar-members"),
    tags: await rows("/tags"),
    folders: await rows("/folders"),
    trashed_folders: (await request("GET", "/folders/trash")).body.items,
    dismissed: [...(await rows("/people/hidden")), ...(await rows("/cleanup/dismissed"))],
  };
}

/** 앱이 `/sync`의 답을 넣는 규칙(docs/CACHING.md 5-2 "답을 넣는 규칙"). */
function apply(state: State, body: Json): State {
  const replaced = new Set<string>([...body.photos.map(({ id }: Json) => id), ...body.removed_photo_ids]);
  const removed = new Set<string>(body.removed_photo_ids);
  const days = new Set<string>(body.days);
  const faceIds = new Set<string>(body.faces.map(({ id }: Json) => id));
  const next: State = {
    ...state,
    photos: [...state.photos.filter(({ id }) => !replaced.has(id)), ...body.photos],
    photo_tags: [...state.photo_tags.filter(({ photo_id }) => !replaced.has(photo_id)), ...body.photo_tags],
    memos: [
      ...state.memos.filter(({ target_kind, target_id }) => !(target_kind === "day" ? days : replaced).has(target_id)),
      ...body.memos,
    ],
    links: [...state.links.filter(({ photo_id }) => !replaced.has(photo_id)), ...body.links],
    faces: [...state.faces.filter(({ id, photo_id }) => !faceIds.has(id) && !removed.has(photo_id)), ...body.faces],
    similar_members: state.similar_members.filter(({ photo_id }) => !removed.has(photo_id)),
  };
  const similar = body.similar;
  if (similar !== null) {
    const groups = new Set<string>(similar.group_ids);
    const photos = new Set<string>(similar.photo_ids);
    next.similar_groups = [...(similar.full ? [] : next.similar_groups.filter(({ id }) => !groups.has(id))), ...similar.groups];
    next.similar_members = [
      ...(similar.full ? [] : next.similar_members.filter(({ group_id, photo_id }) => !groups.has(group_id) && !photos.has(photo_id))),
      ...similar.members,
    ];
  }
  if (body.tags !== null) next.tags = body.tags;
  if (body.folders !== null) next.folders = body.folders;
  if (body.trashed_folders !== null) next.trashed_folders = body.trashed_folders;
  if (body.dismissed_suggestions !== null) next.dismissed = body.dismissed_suggestions;
  return next;
}

/**
 * 앱처럼 토큰을 먼저 받고 전체를 받은 뒤 `write`를 하고, `/sync`의 답을 넣은 목록이 다시 전체를 받은 것과 같은지 본다.
 * `write`가 목록에 보이는 것을 바꿨는지도 봐서, 아무것도 바뀌지 않아 저절로 통과하는 일을 막는다.
 */
async function expectCaught(write: () => Promise<unknown>) {
  const { token } = await sync();
  const before = await fullState();
  const appBefore = await appLists();
  await write();
  const after = await fullState();
  expect(normalize(after)).not.toStrictEqual(normalize(before));
  const body = await sync(token);
  expect(body.full_required).toBeUndefined();
  expect(normalize(apply(before, body))).toStrictEqual(normalize(after));
  const test = expect.getState().currentTestName ?? "";
  caughtInTest[test] = (caughtInTest[test] ?? 0) + 1;
  recorded.push({ name: `${test} ${caughtInTest[test]}`, token, before: appBefore, after: await appLists(), sync: body });
  return body;
}

/**
 * 앱 시험(ios/ChaenpicsTests/SyncTests.swift)이 같은 경우를 앱의 코드로 다시 넣어 보는 고정값.
 * 앱이 전체 받기로 읽는 목록을 그대로(얼굴은 벡터까지) 한 장에 담는다. 목록의 `items`는 `rows`의 번호다. 앱은 이 목록을 가짜 서버로 내주고
 * `/sync`의 답을 넣은 목록이 다시 전체를 받은 목록과 같은지 본다. 값은 시험마다 바뀌어(새 id, 시각) 경우의 이름만 견주고,
 * 바꾸려면 `WRITE_SYNC_FIXTURES=1 npm test`로 다시 쓴다.
 */
const FIXTURE = join(import.meta.dirname, "../../docs/fixtures/sync-cases.json");
const APP_LISTS = [
  "/faces",
  "/people/hidden",
  "/cleanup/dismissed",
  "/photo-tags",
  "/memos",
  "/links",
  "/similar-members",
  "/similar-groups",
  "/tags",
  "/photos",
  "/photos/trash",
  "/folders",
  "/folders/trash",
];
const recorded: Json[] = [];
const caughtInTest: Record<string, number> = {};

async function appLists(): Promise<Record<string, Json>> {
  const lists: Record<string, Json> = {};
  for (const path of APP_LISTS) {
    const { status, body } = await request("GET", path);
    expect(status).toBe(200);
    // 휴지통의 폴더 칸은 한 장으로 다 준다(`next_cursor`가 없다).
    lists[path] = { ...body, items: "next_cursor" in body ? await rows(path) : body.items, next_cursor: null };
  }
  return lists;
}

/** `-t`로 몇 개만 돌렸는지. 그때는 경우가 일부만 모여, 고정값과 견주거나 그것으로 덮어쓰면 안 된다. */
const isFiltered = (task: RunnerTask): boolean =>
  task.type === "test" ? task.mode === "skip" || task.mode === "todo" : task.tasks.some(isFiltered);

afterAll(({}, file) => {
  if (recorded.length === 0 || isFiltered(file)) return;
  if (process.env.WRITE_SYNC_FIXTURES === "1") {
    // 경우마다 시드의 같은 행이 되풀이돼서, 행은 한 번만 적고 목록은 그 번호로 적는다. 그대로 적으면 5MB가 넘는다.
    const rowsOf = new Map<string, number>();
    const index = (row: Json) => {
      const text = JSON.stringify(row);
      if (!rowsOf.has(text)) rowsOf.set(text, rowsOf.size);
      return rowsOf.get(text)!;
    };
    const indexed = (lists: Record<string, Json>) =>
      Object.fromEntries(Object.entries(lists).map(([path, list]) => [path, { ...list, items: list.items.map(index) }]));
    const cases = recorded.map(({ before, after, ...rest }) => ({ ...rest, before: indexed(before), after: indexed(after) }));
    writeFileSync(FIXTURE, `${JSON.stringify({ rows: [...rowsOf.keys()].map((text) => JSON.parse(text)), cases })}\n`);
    return;
  }
  const saved = JSON.parse(readFileSync(FIXTURE, "utf8")) as { cases: Json[] };
  expect(saved.cases.map(({ name }) => name), "경우가 바뀌었다. WRITE_SYNC_FIXTURES=1 npm test로 다시 쓴다").toStrictEqual(
    recorded.map(({ name }) => name),
  );
});

/** 2xx가 아니면 실패로 본다. 쓰기가 거절되면 시험이 뜻을 잃는다. */
const ok = async (method: string, path: string, payload: unknown) => {
  const response = await request(method, path, payload);
  expect(response.status, `${method} ${path} ${JSON.stringify(response.body)}`).toBeLessThan(300);
  return response.body;
};
const changeId = () => crypto.randomUUID();
const undo = (id: string, confirmed_count?: number) => ok("POST", `/changes/${id}/undo`, { confirmed_count });

/** 사진 앱에서 가져온 새 사진. 파일을 로컬 R2에 넣고 기록한다(test/uploads.test.ts와 같은 순서). */
async function upload(content: string) {
  const sha256 = createHash("sha256").update(content).digest("hex");
  const md5 = createHash("md5").update(content).digest("hex");
  const { uploads } = await ok("POST", "/uploads", { sha256, file_name: "IMG_0001.HEIC" });
  for (const [file, body] of [[uploads.original, content], [uploads.thumb_sm, "sm"], [uploads.thumb_lg, "lg"]] as const) {
    expect((await fetch(file.url, { method: file.method, headers: file.headers, body })).status).toBe(200);
  }
  return ok("POST", "/photos", {
    folder_id: "folder-inbox",
    sha256,
    mime: "image/heic",
    bytes: Buffer.byteLength(content),
    md5,
    width: 4032,
    height: 3024,
    duration_ms: null,
    kind: "photo",
    favorite: false,
    film_stock: null,
    roll_no: null,
    taken_at_original: "2026-12-19T15:30:00Z",
    taken_at_override: null,
    tz_offset: 540,
    lat: null,
    lng: null,
    location_override: null,
    place_name: null,
    source: "photo_library",
    source_asset_id: `asset-${sha256.slice(0, 8)}`,
    file_name: "IMG_0001.HEIC",
    exif_json: null,
  });
}

/** 30일이 지난 휴지통 사진을 정기 실행처럼 완전히 지운다. 목데이터에는 파일이 없어 R2에 넣는다(test/purge.test.ts). */
async function purge(ids: string[]) {
  const { DB, BUCKET } = await server.env();
  for (const id of ids) {
    const photo = (await DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>())!;
    for (const key of [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key]) await BUCKET.put(key, id);
    await DB.prepare("UPDATE photos SET deleted_at = '2026-01-01T00:00:00Z' WHERE id = ?").bind(id).run();
  }
  const { purged_photo_ids } = await purgeTrash(await server.env(), { clock: () => Date.parse("2026-12-20T00:00:00Z") });
  expect(purged_photo_ids.toSorted()).toEqual(ids.toSorted());
}

const BOX = { x: 0.25, y: 0.1, width: 0.2, height: 0.3 };
const SIMILAR_MEMBER = (photo_id: string, index: number) => ({ photo_id, distance: index * 0.1, keep: index === 0 });

const tokenParts = (token: string) => JSON.parse(Buffer.from(token, "base64url").toString()) as Json;
const tokenOf = (parts: Json) => Buffer.from(JSON.stringify(parts)).toString("base64url");

describe("GET /sync 토큰", () => {
  it("since 없이 부르면 지금의 토큰만 주고, 바뀐 것이 없으면 빈 답이어야 한다", async () => {
    const { token, ...rest } = await sync();
    expect(rest).toStrictEqual({});
    // 토큰의 at은 초 단위 지금 시각이라 두 번 부르는 사이에 초가 바뀔 수 있다.
    const { at: _at, ...anchors } = tokenParts(token);
    const { token: again, ...changes } = await sync(token);
    const { at: _againAt, ...againAnchors } = tokenParts(again);
    expect(againAnchors).toStrictEqual(anchors);
    expect(changes).toStrictEqual({
      photos: [],
      removed_photo_ids: [],
      days: [],
      photo_tags: [],
      memos: [],
      links: [],
      faces: [],
      similar: null,
      tags: null,
      folders: null,
      trashed_folders: null,
      dismissed_suggestions: null,
    });
  });

  it("모양이 틀린 토큰은 400 invalid_token이어야 한다", async () => {
    expect((await request("GET", "/sync?since=garbage")).body).toStrictEqual({ error: "invalid_token" });
    const parts = tokenParts((await sync()).token);
    expect((await request("GET", `/sync?since=${tokenOf({ ...parts, v: 2 })}`)).status).toBe(400);
  });

  it("바뀐 것이 없을 때 읽은 행은 50행 안쪽이어야 한다", async () => {
    const { DB } = await server.env();
    const first = await readSync(DB, undefined);
    const again = await readSync(DB, first.body.token);
    expect((again.body as Json).photos).toEqual([]);
    expect(first.rows_read + again.rows_read).toBeLessThan(50);
  });

  it("전체 받기 전에 받은 토큰으로 이으면, 전체 받기 앞뒤의 변경이 모두 와야 한다", async () => {
    const { token } = await sync();
    const early = await ok("PATCH", "/photos", { photos: [{ id: "photo-01", set: { favorite: true } }] });
    const before = await fullState();
    await ok("POST", "/photos/trash", { photo_ids: ["photo-02"] });
    const body = await sync(token);
    expect(body.photos.map(({ id }: Json) => id).sort()).toEqual(["photo-01", "photo-02"]);
    expect(normalize(apply(before, body))).toStrictEqual(normalize(await fullState()));
    expect(early.changed_count).toBe(1);
  });
});

describe("변경마다 /sync가 잡는다", () => {
  it("새 폴더", () => expectCaught(() => ok("POST", "/folders", { name: "새 폴더", parent_id: null })));

  it("폴더 이름 바꾸기", async () => {
    const body = await expectCaught(() => ok("PATCH", "/folders/folder-jeju", { name: "2026.10 제주도" }));
    expect(body.folders.find(({ id }: Json) => id === "folder-jeju").name).toBe("2026.10 제주도");
    // 사진 없는 기록이라 사진을 다시 주거나 지운 사진으로 알리지 않는다.
    expect([body.photos, body.removed_photo_ids, body.days]).toEqual([[], [], []]);
  });

  it("여행 폴더의 블로그 글 주소 붙이기와 되돌리기", async () => {
    const url = "https://example.com/2026/10/jeju";
    let set: Json = {};
    // 사진의 기록도 새 줄도 없이 주소만 바뀐다. 다른 기기의 목록에 주소가 와야 한다.
    const body = await expectCaught(
      async () => (set = await ok("PATCH", "/folders/folder-jeju/blog_url", { change_id: changeId(), url })),
    );
    expect(body.folders.find(({ id }: Json) => id === "folder-jeju").blog_url).toBe(url);
    expect([body.photos, body.removed_photo_ids, body.days]).toEqual([[], [], []]);
    const undone = await expectCaught(() => undo(set.change_id));
    expect(undone.folders.find(({ id }: Json) => id === "folder-jeju").blog_url).toBeNull();
  });

  it("빈 폴더 지우기와 되돌리기", async () => {
    const { id } = await ok("POST", "/folders", { name: "빈 폴더", parent_id: null });
    let removed: Json = {};
    const payload = { change_id: changeId(), confirmed_photo_count: 0, confirmed_folder_count: 0 };
    // 사진의 기록도 새 줄도 없이 지운 시각만 바뀐다. 다른 기기의 목록에서 빠져야 한다.
    const body = await expectCaught(async () => (removed = await ok("POST", `/folders/${id}/remove`, payload)));
    expect(body.folders.map((folder: Json) => folder.id)).not.toContain(id);
    expect([body.photos, body.removed_photo_ids]).toEqual([[], []]);
    const undone = await expectCaught(() => undo(removed.change_id));
    expect(undone.folders.map((folder: Json) => folder.id)).toContain(id);
  });

  it("폴더만 지우기와 되돌리기", async () => {
    let removed: Json = {};
    const payload = { change_id: changeId(), confirmed_photo_count: 4, confirmed_folder_count: 2 };
    await expectCaught(async () => (removed = await ok("POST", "/folders/folder-jeju/remove", payload)));
    await expectCaught(() => undo(removed.change_id, 4));
  });

  it("안의 것까지 휴지통으로와 되돌리기", async () => {
    let trashed: Json = {};
    const payload = { change_id: changeId(), confirmed_photo_count: 27, confirmed_folder_count: 3 };
    const body = await expectCaught(async () => (trashed = await ok("POST", "/folders/folder-jeju/trash", payload)));
    expect(body.trashed_folders.map(({ id }: Json) => id)).toEqual(["folder-jeju"]);
    expect(body.photos.filter(({ trash_folder_id }: Json) => trash_folder_id === "folder-jeju")).toHaveLength(27);
    await expectCaught(() => undo(trashed.change_id, 27));
  });

  it("휴지통의 폴더 칸 복구와 되돌리기, 사진 하나 꺼내기", async () => {
    await ok("POST", "/folders/folder-jeju/trash", { change_id: changeId(), confirmed_photo_count: 27, confirmed_folder_count: 3 });
    // 칸의 사진 하나를 꺼내면 칸의 사진 수가 줄어 칸을 다시 준다.
    const single = (await rows("/photos/trash"))[0]!.id;
    const out = await expectCaught(() => ok("POST", "/photos/restore", { photo_ids: [single] }));
    expect(out.trashed_folders[0].photo_count).toBe(26);
    let restored: Json = {};
    const payload = { change_id: changeId(), confirmed_photo_count: 26, confirmed_folder_count: 3 };
    await expectCaught(async () => (restored = await ok("POST", "/folders/folder-jeju/restore", payload)));
    await expectCaught(() => undo(restored.change_id, 26));
  });

  it("사진이 남지 않은 폴더 칸 빼기", async () => {
    const { id } = await ok("POST", "/folders", { name: "빈 폴더", parent_id: null });
    await ok("POST", "/folders/" + id + "/trash", { change_id: changeId(), confirmed_photo_count: 0, confirmed_folder_count: 1 });
    const body = await expectCaught(() => ok("POST", `/folders/${id}/trash/clear`, {}));
    expect(body.trashed_folders).toEqual([]);
  });

  it("새로 올린 사진", () => expectCaught(() => upload("새 사진 하나")));

  it("사진 수정(폴더 옮기기, 즐겨찾기, 장소)", () =>
    expectCaught(() =>
      ok("PATCH", "/photos", {
        photos: [
          { id: "photo-01", set: { folder_id: "folder-archive", favorite: true } },
          { id: "photo-02", set: { place_name: "애월", place_detail: "애월읍 · 제주" } },
        ],
        confirmed_count: 2,
      }),
    ));

  it("휴지통에 넣기와 복구", async () => {
    await expectCaught(() => ok("POST", "/photos/trash", { photo_ids: ["photo-01", "photo-02"], confirmed_count: 2 }));
    await expectCaught(() => ok("POST", "/photos/restore", { photo_ids: ["photo-01"] }));
  });

  it("라이브 영상 끄고 켜기", async () => {
    await expectCaught(() => ok("POST", "/photos/live-off", { photo_ids: ["photo-03"] }));
    await expectCaught(() => ok("POST", "/photos/live-on", { photo_ids: ["photo-03"] }));
  });

  it("새 태그와 새 반려동물(기록이 남지 않는 쓰기)", async () => {
    await expectCaught(() => ok("POST", "/tags", { kind: "topic", name: "저녁놀" }));
    await expectCaught(() => ok("POST", "/people", { kind: "pet", name: "보리" }));
  });

  it("사진의 태그, 메모, 링크와 하루 메모", async () => {
    await expectCaught(() => ok("PATCH", "/photo-tags", { photo_ids: ["photo-01", "photo-02"], add_tag_ids: ["tag-sea"], confirmed_count: 2 }));
    const { memos } = await expectCaught(() => ok("POST", "/memos", { photo_id: "photo-01", body: "메모" }));
    const memo = memos.find(({ target_id }: Json) => target_id === "photo-01");
    await expectCaught(() => ok("PATCH", `/memos/${memo.id}`, { body: "고친 메모" }));
    await expectCaught(() => ok("POST", `/memos/${memo.id}/remove`, {}));
    await expectCaught(() => ok("POST", "/memos", { day: "2026-10-02", body: "하루 메모" }));
    const { links } = await expectCaught(() => ok("POST", "/links", { photo_id: "photo-01", url: "https://example.com", label: null, app: null }));
    const link = links.find(({ photo_id }: Json) => photo_id === "photo-01");
    await expectCaught(() => ok("PATCH", `/links/${link.id}`, { label: "이름" }));
    await expectCaught(() => ok("POST", `/links/${link.id}/remove`, {}));
  });

  it("얼굴 올리기와 빈 벡터 채우기. 벡터는 주지 않고 있는지만 준다", async () => {
    const added = await expectCaught(() =>
      ok("POST", "/faces", { change_id: changeId(), faces: [{ id: "face-new-1", photo_id: "photo-01", bbox: BOX, embedding: [] }] }),
    );
    expect(added.faces).toStrictEqual([{ id: "face-new-1", photo_id: "photo-01", tag_id: null, bbox: BOX, has_embedding: false }]);
    const filled = await expectCaught(() =>
      ok("POST", "/faces", { change_id: changeId(), faces: [{ id: "face-new-1", photo_id: "photo-01", bbox: BOX, embedding: [0.1, 0.2] }] }),
    );
    expect(filled.faces).toStrictEqual([{ id: "face-new-1", photo_id: "photo-01", tag_id: null, bbox: BOX, has_embedding: true }]);
  });

  it("인물 탭: 이름 붙이기, 이름 바꾸기, 숨기기, 합치기", async () => {
    await expectCaught(() =>
      ok("POST", "/faces/name", { change_id: changeId(), face_ids: ["face-b-1"], name: "새사람", confirmed_count: 1 }),
    );
    await expectCaught(() => ok("PATCH", "/people/tag-kongi", { name: "콩이네" }));
    await expectCaught(() => ok("POST", "/people/hidden", { kind: "hidden_face", target_ids: ["face-c-1"], hidden: true }));
    await expectCaught(() => ok("POST", "/people/hidden", { kind: "hidden_person", target_ids: ["tag-jimin"], hidden: true }));
    const jimin = (await rows("/photo-tags")).filter(({ tag_id }) => tag_id === "tag-jimin").length;
    await expectCaught(() => ok("POST", "/people/tag-jimin/merge", { change_id: changeId(), into: "tag-mom", confirmed_count: jimin }));
  });

  it("인물 탭: 이 사람이 아니에요(이름 떼기)와 그 되돌리기", async () => {
    // face-mom-1의 사진에는 그 사람의 얼굴이 남지 않아 태그가 떨어지고, face-mom-2의 사진에는 남은 얼굴이 있어 태그가 남는다.
    await sql(`INSERT INTO faces VALUES ('face-mom-9', 'photo-34', 'tag-mom', '{"x":0,"y":0,"width":0.1,"height":0.1}', '[]')`);
    const body = await expectCaught(() =>
      ok("POST", "/faces/unname", { change_id: changeId(), face_ids: ["face-mom-1", "face-mom-2"], tag_id: "tag-mom", confirmed_count: 2 }),
    );
    expect(body.faces.map(({ id, tag_id }: Json) => [id, tag_id])).toEqual([
      ["face-mom-1", null],
      ["face-mom-2", null],
    ]);
    expect(body.photos.map(({ id }: Json) => id)).toEqual(["photo-28"]);
    const unnamed = await ok("POST", "/faces/unname", { change_id: changeId(), face_ids: ["face-mom-3"], tag_id: "tag-mom", confirmed_count: 1 });
    await expectCaught(() => undo(unnamed.change_id));
  });

  it("임시 태그 남기기와 지우기", async () => {
    await sql("UPDATE tags SET created_at = ? WHERE status = 'temporary'", utc(Date.now() - 40 * DAY));
    await expectCaught(() => ok("POST", "/temporary-tags/keep", { tag_ids: ["tag-wave"] }));
    const photoIds = (await rows("/photo-tags")).filter(({ tag_id }) => tag_id === "tag-calm").map(({ photo_id }) => photo_id);
    await expectCaught(() =>
      ok("POST", "/temporary-tags/remove", {
        change_id: changeId(),
        tags: [{ id: "tag-calm", photo_ids: photoIds }],
        confirmed_count: photoIds.length,
      }),
    );
  });

  it("정리 화면의 다시 추천 안 함과 그 해제", async () => {
    await expectCaught(() => ok("POST", "/cleanup/dismissed", { kind: "screenshot", target_id: "photo-01" }));
    await expectCaught(() => ok("POST", "/cleanup/dismissed/remove", { kind: "screenshot", target_id: "photo-01" }));
  });

  it("비슷한 사진 묶음: 폰이 올림, 직접 묶기, 풀기, 한 장 빼기", async () => {
    const photoIds = ["photo-50", "photo-51", "photo-52"];
    await expectCaught(() =>
      ok("POST", "/similar-groups", { change_id: changeId(), photo_ids: photoIds, groups: [{ members: photoIds.map(SIMILAR_MEMBER) }] }),
    );
    await expectCaught(() => ok("POST", "/similar-groups/manual", { change_id: changeId(), photo_ids: ["photo-10", "photo-11"], cover_photo_id: "photo-10" }));
    await expectCaught(() => ok("PATCH", "/similar-groups/group-1", { change_id: changeId(), stacked: false }));
    await expectCaught(() => ok("POST", "/similar-groups/group-1/members/remove", { change_id: changeId(), photo_id: "photo-45" }));
  });

  it("되돌리기: 사진, 메모, 인물, 묶음, 임시 태그", async () => {
    const trashed = await ok("POST", "/photos/trash", { photo_ids: ["photo-01", "photo-02"], confirmed_count: 2 });
    await expectCaught(() => undo(trashed.change_id, 2));
    const memo = await ok("POST", "/memos", { day: "2026-10-02", body: "하루 메모" });
    await expectCaught(() => undo(memo.change_id));
    const named = await ok("POST", "/faces/name", { change_id: changeId(), face_ids: ["face-b-1"], name: "새사람", confirmed_count: 1 });
    await expectCaught(() => undo(named.change_id, 1));
    const grouped = await ok("POST", "/similar-groups/manual", { change_id: changeId(), photo_ids: ["photo-10", "photo-11"], cover_photo_id: "photo-10" });
    await expectCaught(() => undo(grouped.change_id));
    await sql("UPDATE tags SET created_at = ? WHERE status = 'temporary'", utc(Date.now() - 40 * DAY));
    const photoIds = (await rows("/photo-tags")).filter(({ tag_id }) => tag_id === "tag-calm").map(({ photo_id }) => photo_id);
    const removed = await ok("POST", "/temporary-tags/remove", {
      change_id: changeId(),
      tags: [{ id: "tag-calm", photo_ids: photoIds }],
      confirmed_count: photoIds.length,
    });
    await expectCaught(() => undo(removed.change_id, photoIds.length));
  });

  it("완전히 지우기: 대표 사진이 바뀐 묶음, 얼굴, 숨긴 얼굴, 폴더의 대표 사진까지", async () => {
    await ok("POST", "/people/hidden", { kind: "hidden_face", target_ids: ["face-a-1"], hidden: true });
    await sql("UPDATE folders SET cover_photo_id = 'photo-28' WHERE id = 'folder-archive'");
    const body = await expectCaught(() => purge(["photo-46", "photo-28"]));
    expect(body.removed_photo_ids).toEqual(["photo-28", "photo-46"]);
    expect(body.similar.full).toBe(true);
  });
});

/** `photo-01`을 본뜬 사진을 기록 없이 `n`장 더한다(폴더째 올린 것과 같다). */
const addPhotos = (n: number, prefix: string) =>
  sql(
    `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1)
     INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
       favorite, taken_at_original, tz_offset, source, file_name, imported_at)
     SELECT ?2 || '-' || i, folder_id, ?2 || '-' || i, 'o/' || ?2 || i, 's/' || ?2 || i, 'l/' || ?2 || i, mime, bytes, width,
       height, kind, favorite, taken_at_original, tz_offset, source, file_name, imported_at
     FROM n, photos p WHERE p.id = 'photo-01'`,
    n,
    prefix,
  );

/** 폰이 얼굴 `n`개를 올린 것과 같은 인물 기록. 기록의 `faces` 키만 `/sync`가 본다. */
const detectRecord = (n: number, prefix: string) =>
  sql(
    `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1)
     INSERT INTO person_changes (change_id, action, before_json, after_json, changed_at)
     SELECT 'detect-' || ?2, 'detect', '{}', json_object('faces', json_group_object(?2 || '-face-' || i, json('{}'))), '2026-12-28T00:00:00Z'
     FROM n`,
    n,
    prefix,
  );

describe("함정", () => {
  it("토큰을 만든 뒤에 끝난 되돌리기의 시각이 토큰보다 앞서도 잡아야 한다", async () => {
    const trashed = await ok("POST", "/photos/trash", { photo_ids: ["photo-05"] });
    const { token } = await sync();
    const before = await fullState();
    await undo(trashed.change_id);
    // 요청을 받은 시각을 적고 쓰기는 늦게 끝난 되돌리기. 토큰의 시각보다 4분 앞선 시각이 남는다.
    await sql("UPDATE photo_changes SET undone_at = ? WHERE change_id = ?", utc(Date.parse(tokenParts(token).at) - 4 * 60 * 1000), trashed.change_id);
    const body = await sync(token);
    expect(body.photos.map(({ id }: Json) => id)).toEqual(["photo-05"]);
    expect(normalize(apply(before, body))).toStrictEqual(normalize(await fullState()));
  });

  it("같은 초에 되돌린 변경을 두 번 받아도 같은 값이어야 한다", async () => {
    const trashed = await ok("POST", "/photos/trash", { photo_ids: ["photo-05"] });
    const { token } = await sync();
    const before = await fullState();
    await undo(trashed.change_id);
    const first = await sync(token);
    const again = await sync(first.token);
    expect(again.photos.map(({ id }: Json) => id)).toEqual(["photo-05"]);
    expect(normalize(apply(apply(before, first), again))).toStrictEqual(normalize(await fullState()));
  });

  it("가장 나중에 올린 사진을 지운 뒤 새 사진이 그 rowid를 받으면 전체 받기로 돌려야 한다", async () => {
    const last = await upload("곧 지울 사진");
    const { token } = await sync();
    await ok("POST", "/photos/trash", { photo_ids: [last.id] });
    await purge([last.id]);
    const next = await upload("그 자리에 들어온 사진");
    const { DB } = await server.env();
    const rowid = await DB.prepare("SELECT rowid FROM photos WHERE id = ?").bind(next.id).first<number>("rowid");
    // 이 시험이 보려는 상황인지: 새 사진이 지운 사진의 rowid를 다시 받았다.
    expect(tokenParts(token).photos).toEqual([rowid, last.id]);
    const body = await sync(token);
    expect(body).toStrictEqual({ full_required: "photo_rowid_reused", token: expect.any(String) });
    // 전체 받기와 함께 받은 토큰은 바로 이어 쓸 수 있다.
    expect((await sync(body.token)).full_required).toBeUndefined();
  });

  it("토큰의 기록 줄이 없으면(DB를 다시 넣음) 전체 받기로 돌려야 한다", async () => {
    const parts = tokenParts((await sync()).token);
    const body = await sync(tokenOf({ ...parts, photo_changes: [999_999, "x"] }));
    expect(body.full_required).toBe("history_replaced");
  });

  it("바뀐 사진이 1,000장이면 주고, 1,001장이면 본문을 읽지 않고 전체 받기로 돌려야 한다", async () => {
    const { DB } = await server.env();
    const { token } = await sync();
    await addPhotos(1_000, "at");
    const atLimit = await readSync(DB, token);
    expect(atLimit.body.full_required).toBeUndefined();
    expect((atLimit.body as Json).photos).toHaveLength(1_000);

    await addPhotos(1, "over");
    const over = await readSync(DB, token);
    expect(over.body.full_required).toBe("too_many_changes");
    // 한도에서 멈춰 세기만 한다. 1,000장을 읽을 때(사진마다 열 몇 행)보다 훨씬 적다.
    expect(over.rows_read).toBeLessThan(atLimit.rows_read / 3);
    // 같이 온 토큰으로 이으면 그 뒤의 변경만 온다.
    expect(await readSync(DB, over.body.token)).toMatchObject({ body: { photos: [] } });
  });

  it("짧은 물음 뒤 본문을 읽기 전에 쓰기가 끼어 한도를 넘어도, 한도 위로 읽지 않고 전체 받기로 돌려야 한다", async () => {
    const { DB } = await server.env();
    const { token } = await sync();
    await ok("PATCH", "/photos", { photos: [{ id: "photo-01", set: { favorite: true } }], confirmed_count: 1 });
    const result = await readSync(DB, token, () => addPhotos(5_000, "late"));
    expect(result.body.full_required).toBe("too_many_changes");
    // 본문 문장마다 바뀐 사진을 1,001장까지만 읽는다(재 보니 1만 1천 행쯤). 한도가 없으면 5,001장을 문장마다 읽어 4만 7천 행쯤이다.
    expect(result.rows_read).toBeLessThan(15_000);
  });

  it("바뀐 얼굴이 5,000개면 주고, 5,001개면 전체 받기로 돌려야 한다", async () => {
    const { DB } = await server.env();
    const { token } = await sync();
    await detectRecord(5_000, "a");
    expect((await readSync(DB, token)).body.full_required).toBeUndefined();
    await detectRecord(1, "b");
    const over = await readSync(DB, token);
    expect(over.body.full_required).toBe("too_many_changes");
  });

  it("짧은 물음 뒤 본문을 읽기 전에 얼굴 기록이 끼어 한도를 넘어도 전체 받기로 돌려야 한다", async () => {
    const { DB } = await server.env();
    const { token } = await sync();
    await detectRecord(1, "first");
    const result = await readSync(DB, token, () => detectRecord(5_001, "late"));
    expect(result.body.full_required).toBe("too_many_changes");
  });

  it("흐림 점수는 기록이 없어 /sync에 오지 않는다(하루 한 번 전체 받기가 맞춘다)", async () => {
    const { token } = await sync();
    await ok("POST", "/photos/blur", { photos: [{ id: "photo-01", blur_score: 12.5 }] });
    expect((await sync(token)).photos).toEqual([]);
  });
});

/**
 * 쓰기 라우트를 새로 만들면 여기서 실패한다. `/sync`가 그 변경을 어디서 보는지 정하고, 위에 시험을 더한 뒤 이 목록에 넣는다.
 * 기록이 남지 않는 쓰기는 docs/CACHING.md 5-2 "변경마다 빠지지 않는지"에도 적는다.
 */
const WRITE_ROUTES: Record<string, string> = {
  "index.ts POST /changes/:id/undo": "undone_at",
  "auth.ts POST /apple": "목록 밖",
  "auth.ts POST /logout": "목록 밖",
  "backups.ts POST /": "목록 밖",
  "devices.ts POST /:id": "목록 밖",
  "devices.ts POST /:id/remove": "목록 밖",
  "uploads.ts POST /": "목록 밖(주소만 줌)",
  "folders.ts POST /": "folders의 rowid",
  "folders.ts PATCH /:id": "photo_changes(사진 없는 folder_rename 줄)",
  "folders.ts POST /:id/remove": "person_changes(folder_remove)와 photo_changes",
  "folders.ts POST /:id/trash": "person_changes(folder_trash)와 photo_changes",
  "folders.ts POST /:id/restore": "person_changes(folder_restore)와 photo_changes",
  "folders.ts POST /:id/trash/clear": "person_changes(folder_trash_clear)",
  "folders.ts PATCH /:id/blog_url": "person_changes(folder_blog)",
  "photos.ts POST /": "photos의 rowid",
  "photos.ts PATCH /": "photo_changes",
  "photos.ts POST /trash": "photo_changes",
  "photos.ts POST /restore": "photo_changes",
  "photos.ts POST /live-off": "photo_changes",
  "photos.ts POST /live-on": "photo_changes",
  "photos.ts POST /blur": "못 잡음(하루 한 번 전체)",
  "photos.ts POST /purge": "purge_log",
  "library.ts POST /tags": "tags의 rowid",
  "library.ts PATCH /photo-tags": "photo_changes",
  "library.ts POST /memos": "photo_changes",
  "library.ts PATCH /memos/:id": "photo_changes",
  "library.ts POST /memos/:id/remove": "photo_changes",
  "library.ts POST /links": "photo_changes",
  "library.ts PATCH /links/:id": "photo_changes",
  "library.ts POST /links/:id/remove": "photo_changes",
  "people.ts POST /faces": "person_changes",
  "people.ts POST /faces/embeddings": "목록 밖(읽기만 함)",
  "people.ts POST /people": "tags의 rowid",
  "people.ts PATCH /people/:id": "person_changes",
  "people.ts POST /people/hidden": "person_changes",
  "people.ts POST /faces/name": "person_changes",
  "people.ts POST /faces/unname": "person_changes",
  "people.ts POST /people/:id/merge": "person_changes",
  "temporaryTags.ts POST /temporary-tags/keep": "person_changes",
  "temporaryTags.ts POST /temporary-tags/remove": "person_changes",
  "cleanup.ts POST /cleanup/dismissed": "person_changes",
  "cleanup.ts POST /cleanup/dismissed/remove": "person_changes",
  "similar.ts POST /similar-groups": "person_changes",
  "similar.ts POST /similar-groups/manual": "person_changes",
  "similar.ts PATCH /similar-groups/:id": "person_changes",
  "similar.ts POST /similar-groups/:id/members/remove": "person_changes",
  "copies.ts POST /copy-pairs": "목록 밖(정리 탭이 GET /copy-groups로 그때그때 읽음)",
};

describe("쓰기 라우트 세기", () => {
  it("코드의 쓰기 라우트가 /sync가 어디서 보는지 정한 목록과 같아야 한다", () => {
    const src = join(import.meta.dirname, "../src");
    const files = ["index.ts", ...readdirSync(join(src, "routes")).map((file) => `routes/${file}`)];
    const found = files.flatMap((file) =>
      [...readFileSync(join(src, file), "utf8").matchAll(/\.(post|patch|put|delete)\("([^"]*)"/g)].map(
        ([, method, path]) => `${file.replace("routes/", "")} ${method!.toUpperCase()} ${path}`,
      ),
    );
    expect(found.toSorted()).toEqual(Object.keys(WRITE_ROUTES).toSorted());
  });
});
