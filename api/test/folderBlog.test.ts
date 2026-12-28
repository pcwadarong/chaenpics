import { describe, expect, it } from "vitest";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const POST = "https://example.com/2026/10/jeju";
const OTHER = "https://example.com/2026/10/jeju-2";

const setBlog = (id: string, url: string | null, change_id: string = crypto.randomUUID()) =>
  request("PATCH", `/folders/${id}/blog_url`, { change_id, url });
const undo = (changeId: string) => request("POST", `/changes/${changeId}/undo`, {});
const listed = async (id: string) => ((await server.readAll("/folders")).pages.flat() as Json[]).find((folder) => folder.id === id);
const storedUrl = async (id: string) =>
  (await (await server.env()).DB.prepare("SELECT blog_url FROM folders WHERE id = ?").bind(id).first<{ blog_url: string | null }>())!.blog_url;

/** 확인할 수를 모르는 폴더 작업. 맞지 않는 수로 한 번 보내 409에 온 지금 수로 다시 보낸다. */
async function counted(path: string) {
  const asked = await request("POST", path, { change_id: crypto.randomUUID(), confirmed_photo_count: 999_999, confirmed_folder_count: 999_999 });
  expect(asked.status).toBe(409);
  const { photo_count, folder_count } = asked.body;
  const done = await request("POST", path, { change_id: crypto.randomUUID(), confirmed_photo_count: photo_count, confirmed_folder_count: folder_count });
  expect(done.status).toBe(200);
  return done.body;
}

// 시드: 여행 / 2026.10 제주 / 1일차, 2일차. 맨 위에 받은 편지함, 아카이브, 블로그 대기, 간직.
describe("PATCH /folders/:id/blog_url", () => {
  it("여행 폴더에 주소를 붙이면, 폴더 목록에 그 주소가 나오고 다른 폴더는 비어 있어야 한다", async () => {
    const changeId = crypto.randomUUID();

    const { status, body } = await setBlog("folder-jeju", POST, changeId);

    expect(status).toBe(200);
    expect(body).toEqual({ change_id: changeId, folder_id: "folder-jeju", blog_url: POST });
    expect((await listed("folder-jeju"))!.blog_url).toBe(POST);
    expect((await listed("folder-travel"))!.blog_url).toBeNull();
  });

  it("붙인 주소를 바꾸거나 null로 빼면, 목록의 주소도 그대로 따라 바뀌어야 한다", async () => {
    await setBlog("folder-jeju", POST);

    expect((await setBlog("folder-jeju", OTHER)).body.blog_url).toBe(OTHER);
    expect(await storedUrl("folder-jeju")).toBe(OTHER);
    expect((await setBlog("folder-jeju", null)).body.blog_url).toBeNull();
    expect((await listed("folder-jeju"))!.blog_url).toBeNull();
  });

  it("여행 바로 아래가 아닌 폴더에 붙이면, 409 folder_not_trip이고 아무 기록도 남지 않아야 한다", async () => {
    for (const id of ["folder-travel", "folder-jeju-day1", "folder-inbox"]) {
      const changeId = crypto.randomUUID();
      const { status, body } = await setBlog(id, POST, changeId);
      expect(status, id).toBe(409);
      expect(body.error).toBe("folder_not_trip");
      expect(await storedUrl(id)).toBeNull();
      expect((await undo(changeId)).status).toBe(404);
    }
  });

  it("없는 폴더나 지운 폴더면, 404 folder_not_found여야 한다", async () => {
    await counted("/folders/folder-jeju/trash");

    for (const id of ["folder-nope", "folder-jeju"]) {
      const { status, body } = await setBlog(id, POST);
      expect(status, id).toBe(404);
      expect(body).toEqual({ error: "folder_not_found", folder_ids: [id] });
    }
  });

  it("http와 https 밖의 주소, 공백, 로그인 정보, 2,000자를 넘는 주소면, 400 blog_url_invalid여야 한다", async () => {
    const long = (length: number) => `https://example.com/${"a".repeat(length - "https://example.com/".length)}`;
    const rejected = [
      "javascript:alert(1)",
      "data:text/html,hi",
      "file:///etc/passwd",
      "ftp://example.com/post",
      "example.com/post",
      "",
      " https://example.com/post",
      "https://example.com/post\n",
      "https://exam\tple.com/post",
      "https://example.com/a post",
      "https://user:pass@example.com/post",
      "https://user@example.com/post",
      long(2_001),
      // 보낸 글자는 2,000자 안쪽이어도 %로 바꾸면 넘는다.
      `https://example.com/${"가".repeat(300)}`,
    ];
    for (const url of rejected) {
      const { status, body } = await setBlog("folder-jeju", url);
      expect(status, url).toBe(400);
      expect(body).toEqual({ error: "blog_url_invalid", max_length: 2_000 });
    }
    expect(await storedUrl("folder-jeju")).toBeNull();

    expect((await setBlog("folder-jeju", long(2_000))).status).toBe(200);
    expect((await setBlog("folder-jeju", "http://example.com/post")).status).toBe(200);
  });

  it("한글이 든 주소면, 사진의 링크처럼 %로 바꾼 모양으로 저장해야 한다", async () => {
    const { body } = await setBlog("folder-jeju", "https://example.com/제주");

    expect(body.blog_url).toBe("https://example.com/%EC%A0%9C%EC%A3%BC");
  });

  it("같은 change_id로 같은 요청을 다시 보내면, 또 바꾸지 않고 처음 결과를 주어야 한다", async () => {
    const changeId = crypto.randomUUID();
    await setBlog("folder-jeju", POST, changeId);
    await setBlog("folder-jeju", OTHER);

    expect((await setBlog("folder-jeju", POST, changeId)).body).toEqual({
      change_id: changeId,
      folder_id: "folder-jeju",
      blog_url: POST,
      undone: false,
      replayed: true,
    });
    expect(await storedUrl("folder-jeju")).toBe(OTHER);
    expect((await setBlog("folder-jeju", OTHER, changeId)).body.error).toBe("change_id_reused");
  });

  it("바꾼 것을 되돌리면, 바로 앞의 주소로 돌아가야 한다", async () => {
    await setBlog("folder-jeju", POST);
    const { body } = await setBlog("folder-jeju", OTHER);

    expect((await undo(body.change_id)).status).toBe(200);
    expect(await storedUrl("folder-jeju")).toBe(POST);
    expect((await undo(body.change_id)).body.error).toBe("already_undone");
  });

  it("그 뒤에 다른 기기가 주소를 바꿨으면, 되돌리지 않고 409 changed_later에 그 폴더를 알려야 한다", async () => {
    const { body } = await setBlog("folder-jeju", POST);
    await setBlog("folder-jeju", OTHER);

    expect(await undo(body.change_id)).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: [], folder_ids: ["folder-jeju"] },
    });
    expect(await storedUrl("folder-jeju")).toBe(OTHER);
  });

  it("그 뒤에 폴더를 휴지통에 넣었으면, 되돌리지 않고 409 changed_later여야 한다", async () => {
    const { body } = await setBlog("folder-jeju", POST);
    await counted("/folders/folder-jeju/trash");

    expect((await undo(body.change_id)).body).toMatchObject({ error: "changed_later", folder_ids: ["folder-jeju"] });
    expect(await storedUrl("folder-jeju")).toBe(POST);
  });

  it("`여행`을 폴더만 지워 여행 폴더가 맨 위로 올라가면, 주소는 남고 새로 붙이기만 막혀야 한다", async () => {
    await setBlog("folder-jeju", POST);
    await counted("/folders/folder-travel/remove");
    expect((await listed("folder-jeju"))!.parent_id).toBeNull();

    expect((await listed("folder-jeju"))!.blog_url).toBe(POST);
    expect((await setBlog("folder-jeju", OTHER)).body.error).toBe("folder_not_trip");
    expect((await setBlog("folder-jeju", null)).status).toBe(200);
    expect(await storedUrl("folder-jeju")).toBeNull();
  });

  it("`여행`의 이름을 바꾸면, 아래 폴더의 주소는 남고 새로 붙이기만 막혀야 한다", async () => {
    await setBlog("folder-jeju", POST);
    expect((await request("PATCH", "/folders/folder-travel", { name: "다녀온 곳" })).status).toBe(200);

    expect((await listed("folder-jeju"))!.blog_url).toBe(POST);
    expect((await setBlog("folder-jeju", OTHER)).body.error).toBe("folder_not_trip");
  });

  it("폴더만 지우고 되돌리면, 지운 여행 폴더의 주소가 그대로 돌아와야 한다", async () => {
    await setBlog("folder-jeju", POST);
    const removed = await counted("/folders/folder-jeju/remove");
    expect(await storedUrl("folder-jeju")).toBe(POST);

    expect((await request("POST", `/changes/${removed.change_id}/undo`, { confirmed_count: removed.photo_count })).status).toBe(200);
    expect((await listed("folder-jeju"))!.blog_url).toBe(POST);
  });

  it("통째로 휴지통에 넣고 복구하거나 복구를 되돌려도, 주소를 잃지 않아야 한다", async () => {
    await setBlog("folder-jeju", POST);
    const trashed = await counted("/folders/folder-jeju/trash");
    expect((await request("POST", `/changes/${trashed.change_id}/undo`, { confirmed_count: trashed.photo_count })).status).toBe(200);
    expect((await listed("folder-jeju"))!.blog_url).toBe(POST);

    await counted("/folders/folder-jeju/trash");
    const restored = await counted("/folders/folder-jeju/restore");
    expect((await listed("folder-jeju"))!.blog_url).toBe(POST);
    expect((await request("POST", `/changes/${restored.change_id}/undo`, { confirmed_count: restored.photo_count })).status).toBe(200);
    expect(await storedUrl("folder-jeju")).toBe(POST);
  });
});
