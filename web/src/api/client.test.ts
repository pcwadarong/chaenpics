import { describe, expect, it } from "vitest";
import { ApiError, createClient, listPath, MAX_SNAPSHOT_ATTEMPTS, SnapshotUnstableError } from "./client.ts";

type Reply = { status?: number; body: unknown };

/** 요청 주소마다 차례로 줄 응답을 정해 두는 가짜 서버. 받은 주소를 순서대로 남긴다. */
function fakeServer(routes: Record<string, Reply[]>) {
  const requests: string[] = [];
  const fetch = async (input: RequestInfo | URL) => {
    const url = String(input);
    requests.push(url);
    const reply = routes[url]?.shift();
    if (reply === undefined) throw new Error(`정해 두지 않은 요청: ${url}`);
    return new Response(JSON.stringify(reply.body), { status: reply.status ?? 200 });
  };
  return { client: createClient({ fetch: fetch as typeof globalThis.fetch }), requests };
}

const page = (items: unknown[], revision: string, next_cursor: string | null = null): Reply => ({ body: { items, next_cursor, revision } });
const listChanged: Reply = { status: 409, body: { error: "list_changed" } };

const PHOTOS = listPath<{ id: string }>("/photos");
const FOLDERS = listPath<{ id: string }>("/folders");

describe("readList", () => {
  it("next_cursor가 null이 될 때까지 서버가 준 cursor를 그대로 넣어 받아야 한다", async () => {
    const { client, requests } = fakeServer({
      "/api/photos": [page([{ id: "a" }], "1.0.0", "1.0.0-1-photos/x&y")],
      "/api/photos?cursor=1.0.0-1-photos%2Fx%26y": [page([{ id: "b" }], "1.0.0", "1.0.0-2-photos")],
      "/api/photos?cursor=1.0.0-2-photos": [page([{ id: "c" }], "1.0.0")],
    });

    const list = await client.readList(PHOTOS);

    expect(list).toEqual({ items: [{ id: "a" }, { id: "b" }, { id: "c" }], revision: "1.0.0" });
    expect(requests).toHaveLength(3);
  });

  it("주소에 이미 쿼리가 있을 때 cursor는 &로 이어 붙여야 한다", async () => {
    const { client } = fakeServer({
      "/api/photos?kind=video": [page([{ id: "a" }], "1.0.0", "next")],
      "/api/photos?kind=video&cursor=next": [page([{ id: "b" }], "1.0.0")],
    });

    expect((await client.readList("/photos?kind=video")).items).toHaveLength(2);
  });
});

describe("readSnapshot", () => {
  it("모든 목록의 revision이 같을 때 받는 순서대로 목록을 돌려줘야 한다", async () => {
    const { client, requests } = fakeServer({
      "/api/photos": [page([{ id: "p1" }], "3.0.0")],
      "/api/folders": [page([{ id: "f1" }], "3.0.0")],
    });

    const [photos, folders] = await client.readSnapshot([PHOTOS, FOLDERS]);

    expect(photos).toEqual([{ id: "p1" }]);
    expect(folders).toEqual([{ id: "f1" }]);
    expect(requests).toEqual(["/api/photos", "/api/folders"]);
  });

  it("뒤 목록의 revision이 앞 목록과 다를 때 받은 것을 버리고 처음 목록부터 다시 받아야 한다", async () => {
    const { client, requests } = fakeServer({
      "/api/photos": [page([{ id: "old" }], "3.0.0"), page([{ id: "new" }], "4.0.0")],
      "/api/folders": [page([{ id: "f1" }], "4.0.0"), page([{ id: "f1" }], "4.0.0")],
    });

    const [photos] = await client.readSnapshot([PHOTOS, FOLDERS]);

    expect(photos).toEqual([{ id: "new" }]);
    expect(requests).toEqual(["/api/photos", "/api/folders", "/api/photos", "/api/folders"]);
  });

  it("다음 장에서 409 list_changed를 받을 때 cursor 없이 처음 목록부터 다시 받아야 한다", async () => {
    const { client, requests } = fakeServer({
      "/api/photos": [page([{ id: "a" }], "3.0.0", "c1"), page([{ id: "a" }, { id: "b" }], "4.0.0")],
      "/api/photos?cursor=c1": [listChanged],
      "/api/folders": [page([], "4.0.0")],
    });

    const [photos] = await client.readSnapshot([PHOTOS, FOLDERS]);

    expect(photos).toEqual([{ id: "a" }, { id: "b" }]);
    expect(requests).toEqual(["/api/photos", "/api/photos?cursor=c1", "/api/photos", "/api/folders"]);
  });

  it("같은 목록의 다음 장 revision이 첫 장과 다를 때 409가 없어도 처음 목록부터 다시 받아야 한다", async () => {
    const { client, requests } = fakeServer({
      "/api/photos": [page([{ id: "a" }], "3.0.0", "c1"), page([{ id: "a" }, { id: "b" }], "4.0.0")],
      "/api/photos?cursor=c1": [page([{ id: "b" }], "4.0.0")],
      "/api/folders": [page([], "4.0.0")],
    });

    const [photos] = await client.readSnapshot([PHOTOS, FOLDERS]);

    expect(photos).toEqual([{ id: "a" }, { id: "b" }]);
    expect(requests).toEqual(["/api/photos", "/api/photos?cursor=c1", "/api/photos", "/api/folders"]);
  });

  it(`${MAX_SNAPSHOT_ATTEMPTS}번 연달아 목록이 바뀔 때 더 받지 않고 SnapshotUnstableError를 던져야 한다`, async () => {
    const revisions = Array.from({ length: MAX_SNAPSHOT_ATTEMPTS }, (_, i) => i);
    const { client, requests } = fakeServer({
      "/api/photos": revisions.map((i) => page([], `${i}.0.0`)),
      "/api/folders": revisions.map((i) => page([], `${i + 1}.0.0`)),
    });

    await expect(client.readSnapshot([PHOTOS, FOLDERS])).rejects.toBeInstanceOf(SnapshotUnstableError);
    expect(requests).toHaveLength(MAX_SNAPSHOT_ATTEMPTS * 2);
  });

  it("list_changed가 아닌 409나 다른 오류를 받을 때 다시 받지 않고 그 오류를 던져야 한다", async () => {
    const { client, requests } = fakeServer({
      "/api/photos": [{ status: 400, body: { error: "invalid_cursor" } }],
    });

    const error = await client.readSnapshot([PHOTOS, FOLDERS]).catch((e: unknown) => e);

    expect(error).toBeInstanceOf(ApiError);
    expect(error).toMatchObject({ status: 400, code: "invalid_cursor" });
    expect(requests).toEqual(["/api/photos"]);
  });
});

describe("getJson", () => {
  it("JSON이 아닌 오류 응답을 받을 때 상태 코드와 unreadable_response를 담은 ApiError를 던져야 한다", async () => {
    const fetch = async () => new Response("Bad Gateway", { status: 502 });
    const client = createClient({ fetch: fetch as typeof globalThis.fetch });

    await expect(client.getJson("/folders/inbox")).rejects.toMatchObject({ status: 502, code: "unreadable_response" });
  });

  it("headers를 넘겼을 때 요청마다 그 헤더를 붙여야 한다", async () => {
    const seen: Headers[] = [];
    const fetch = async (_: RequestInfo | URL, init?: RequestInit) => {
      seen.push(new Headers(init?.headers));
      return new Response(JSON.stringify({ id: "folder-inbox" }));
    };
    const client = createClient({ fetch: fetch as typeof globalThis.fetch, headers: () => ({ authorization: "Bearer t" }) });

    await client.getJson("/folders/inbox");

    expect(seen[0]?.get("authorization")).toBe("Bearer t");
  });
});
