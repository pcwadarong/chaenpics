/**
 * 서버 클라이언트(`src/server.ts`). 로그인 쿠키는 정한 서버의 정한 길로만 가고, 오류 글에 남지 않아야 한다.
 */
import { readdirSync, readFileSync } from "node:fs";
import { afterEach, describe, expect, it } from "vitest";
import { openClient, parseServer, readAll, type ReadRoute, ROUTES, type Server, ServerError, sessionValue, SignedOut, type WriteRoute } from "../src/server.ts";
import { cursorOf, type FakeServer, pathOf, startFakeServer } from "./fakeServer.ts";

const COOKIE = "Y2FuYXJ5LWNvb2tpZQ.c2lnbmF0dXJlLWNhbmFyeQ";
const RENEWED = "cmVuZXdlZC1jYW5hcnk.bmV3LXNpZ25hdHVyZQ";

const servers: FakeServer[] = [];
afterEach(async () => {
  await Promise.all(servers.splice(0).map((server) => server.close()));
});

async function serve(handle: Parameters<typeof startFakeServer>[0]) {
  const server = await startFakeServer(handle);
  servers.push(server);
  return server;
}

const serverOf = (url: string) => parseServer(url) as Server;

/** 오류를 받아 둔다. 오류 글에 쿠키가 없는지 같이 본다. */
async function failure(work: () => Promise<unknown>): Promise<ServerError> {
  try {
    await work();
  } catch (error) {
    expect(error).toBeInstanceOf(ServerError);
    expect(String((error as Error).message)).not.toContain(COOKIE);
    expect(String((error as Error).stack)).not.toContain(COOKIE);
    return error as ServerError;
  }
  throw new Error("실패해야 했다");
}

describe("서버 주소", () => {
  it.each([
    ["https://chaenpics-web-staging.example.dev/api/", "https://chaenpics-web-staging.example.dev/api", "staging"],
    ["  https://web.example.dev/api  ", "https://web.example.dev/api", "prod"],
    ["https://api.example.workers.dev", "https://api.example.workers.dev", "prod"],
    ["http://localhost:8797", "http://localhost:8797", "local"],
    ["http://127.0.0.1:8797/", "http://127.0.0.1:8797", "local"],
  ])("%s를 받는다", (input, base, kind) => {
    expect(parseServer(input)).toMatchObject({ base, kind });
  });

  it.each([
    ["http://web.example.dev/api", "https://"],
    ["ftp://web.example.dev", "https://"],
    ["https://user:pass@web.example.dev", "아이디"],
    ["https://web.example.dev/api?x=1", "?"],
    ["https://web.example.dev/api#x", "?"],
    ["web.example.dev", "읽을 수 없어요"],
  ])("%s는 거절한다", (input, message) => {
    expect((parseServer(input) as { error: string }).error).toContain(message);
  });
});

describe("붙여 넣은 쿠키 값", () => {
  it.each([
    [COOKIE, COOKIE],
    [`  ${COOKIE}\r\n`, COOKIE],
    [`__Host-session=${COOKIE}`, COOKIE],
    [`__Host-session=${COOKIE}; Path=/; Secure`, COOKIE],
    [`"${COOKIE}"`, COOKIE],
    [`\u001b[200~${COOKIE}\u001b[201~`, COOKIE],
  ])("%j에서 값만 꺼낸다", (pasted, value) => {
    expect(sessionValue(pasted)).toBe(value);
  });

  it.each([[""], ["abc"], [`${COOKIE}\r\nX-Other: 1`], [`${COOKIE} ${COOKIE}`], ["a.b.c"], ["가나.다라"]])("%j는 거절한다", (pasted) => {
    expect(sessionValue(pasted)).toBeNull();
  });
});

describe("부를 수 있는 길", () => {
  it("읽기 넷과 새 사진 올리기에 쓰는 셋뿐이다. 휴지통, 되살리기, 비우기, 고치기, 원본 받기는 없다", () => {
    expect([...ROUTES].sort()).toEqual([
      "GET /folders",
      "GET /folders/inbox",
      "GET /photos",
      "GET /photos/trash",
      "POST /folders",
      "POST /photos",
      "POST /uploads",
    ]);
  });

  it("목록 밖의 길은 보내지 않는다", async () => {
    const server = await serve(() => ({ body: {} }));
    const client = openClient(serverOf(server.url), COOKIE);
    const outside = ["POST /photos/trash", "POST /photos/restore", "POST /photos/purge", "POST /photos/live-off", "PATCH /photos", "GET /photos/x/original", "GET /photos?x", "POST /folders/x"];
    for (const route of outside) {
      await failure(() => client.request(route as ReadRoute));
      await failure(() => client.send(route as WriteRoute, {}));
    }
    expect(server.requests).toEqual([]);
  });

  it("서버에 닿는 코드는 server.ts, R2에 보내는 코드는 r2.ts뿐이고 r2.ts는 로그인 값을 모른다", () => {
    const sourceDir = new URL("../src/", import.meta.url);
    const files = [
      ...readdirSync(sourceDir).filter((name) => name.endsWith(".ts")).map((name) => [name, new URL(name, sourceDir)] as const),
      ["bulk.ts", new URL("../bulk.ts", import.meta.url)] as const,
    ];
    for (const [name, url] of files) {
      const code = readFileSync(url, "utf8");
      // fetch, http(s) 모듈, undici, 소켓. 워커 스레드(thumbPool)는 같은 프로세스 안이라 넣지 않는다.
      const network = /\bfetch\(|["'](?:node:)?(?:https?|http2|net|tls|dgram)["']|["']undici["']|XMLHttpRequest|WebSocket/.test(code);
      expect(network, name).toBe(name === "server.ts" || name === "r2.ts");
    }
    const server = readFileSync(new URL("../src/server.ts", import.meta.url), "utf8");
    // 보내는 곳은 call 안의 한 곳이다. 시험이 아니면 Node의 fetch를 쓴다.
    expect(server.match(/fetchImpl\(/g)).toHaveLength(1);
    expect(server).toContain("fetchImpl: FetchLike = fetch)");
    // R2로 보내는 곳은 한 줄이고 리다이렉트를 따라가지 않는다. 쿠키, 로그인 값, 서버 클라이언트를 가져오지 않는다(타입만).
    const r2 = readFileSync(new URL("../src/r2.ts", import.meta.url), "utf8");
    const r2Code = r2.replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
    expect(r2Code.match(/\bfetch\(/g)).toHaveLength(1);
    expect(r2Code).toContain('redirect: "error"');
    expect(r2Code).not.toMatch(/cookie|session|authorization|openClient|Client\b/i);
    expect(r2Code.match(/^import .*$/gm)).toEqual(['import type { Server } from "./server.ts";']);
  });
});

describe("요청", () => {
  it("쿠키는 정한 서버에 __Host-session으로만 보낸다", async () => {
    const server = await serve(() => ({ body: { id: "folder-inbox" } }));
    const client = openClient(serverOf(`${server.url}/api`), COOKIE);
    expect(await client.request("GET /folders/inbox")).toEqual({ id: "folder-inbox" });
    expect(server.requests).toEqual([
      expect.objectContaining({ method: "GET", url: "/api/folders/inbox", cookie: `__Host-session=${COOKIE}`, origin: undefined }),
    ]);
  });

  it("리다이렉트를 따라가지 않고, 다른 곳에 쿠키를 보내지 않는다", async () => {
    const elsewhere = await serve(() => ({ body: { id: "x" } }));
    const server = await serve(() => ({ status: 302, headers: { location: `${elsewhere.url}/folders/inbox` }, text: "" }));
    const client = openClient(serverOf(server.url), COOKIE);
    const error = await failure(() => client.request("GET /folders/inbox"));
    expect(error.message).toContain("다른 주소");
    expect(error.status).toBe(302);
    expect(elsewhere.requests).toEqual([]);
  });

  it("Set-Cookie로 새 값이 오면 다음 요청부터 그 값을 쓴다. 비우는 값과 다른 쿠키는 따르지 않는다", async () => {
    let call = 0;
    const server = await serve(() => {
      call++;
      if (call === 1) return { body: {}, headers: { "set-cookie": [`other=1; Path=/`, `__Host-session=${RENEWED}; Max-Age=2592000; Path=/; HttpOnly; Secure`] } };
      if (call === 2) return { body: {}, headers: { "set-cookie": "__Host-session=; Max-Age=0; Path=/; HttpOnly; Secure" } };
      return { body: {} };
    });
    const client = openClient(serverOf(server.url), COOKIE);
    for (let i = 0; i < 3; i++) await client.request("GET /folders/inbox");
    expect(server.requests.map((r) => r.cookie)).toEqual([`__Host-session=${COOKIE}`, `__Host-session=${RENEWED}`, `__Host-session=${RENEWED}`]);
  });

  it("401이면 다시 붙여 넣으라고 알린다", async () => {
    const server = await serve(() => ({ status: 401, body: { error: "unauthorized" } }));
    const error = await failure(() => openClient(serverOf(server.url), COOKIE).request("GET /photos"));
    expect(error).toBeInstanceOf(SignedOut);
    expect(error.message).toContain("새로 복사해 붙여 넣어");
  });

  it("JSON이 아닌 답이면 주소를 확인하라고 알린다(웹 주소에 /api를 빠뜨린 경우)", async () => {
    const server = await serve(() => ({ text: "<!doctype html><title>웹 뷰어</title>", headers: { "content-type": "text/html" } }));
    const error = await failure(() => openClient(serverOf(server.url), COOKIE).request("GET /folders/inbox"));
    expect(error.message).toContain("/api");
  });

  it("거절하면 상태 코드와 서버의 오류 코드를 알린다", async () => {
    const server = await serve(() => ({ status: 403, body: { error: "origin_mismatch" } }));
    const error = await failure(() => openClient(serverOf(server.url), COOKIE).request("GET /folders"));
    expect([error.status, error.code]).toEqual([403, "origin_mismatch"]);
  });

  it("서버에 닿지 못하면 알린다", async () => {
    const server = await serve(() => ({ body: {} }));
    const { url } = server;
    await server.close();
    servers.splice(servers.indexOf(server), 1);
    const error = await failure(() => openClient(serverOf(url), COOKIE).request("GET /folders"));
    expect(error.message).toContain("닿지 못했어요");
  });

  it("모양이 틀린 쿠키로는 클라이언트를 만들지 않는다", () => {
    expect(() => openClient(serverOf("http://localhost:1"), `${COOKIE}\r\nX: 1`)).toThrow(ServerError);
  });
});

describe("목록 끝까지 받기", () => {
  /** `pages`쪽으로 나눈 목록. `changedAt`쪽째에서 `failures`번 409를 준다. */
  function pagedList(pages: number, { changedAt = -1, failures = 0, brokenAt = -1 } = {}) {
    let left = failures;
    return (url: string) => {
      const index = Number(cursorOf(url) ?? 0);
      if (index === changedAt && left > 0) {
        left--;
        return { status: 409, body: { error: "list_changed" } };
      }
      if (index === brokenAt) return { status: 500, body: { error: "internal" } };
      return { body: { items: [{ n: index }], next_cursor: index + 1 < pages ? String(index + 1) : null, revision: "r" } };
    };
  }

  it("다음 쪽이 없을 때까지 받는다", async () => {
    const list = pagedList(3);
    const server = await serve((r) => list(r.url));
    expect(await readAll(openClient(serverOf(server.url), COOKIE), "GET /photos")).toEqual({ items: [{ n: 0 }, { n: 1 }, { n: 2 }], revision: "r" });
    expect(server.requests.map((r) => [pathOf(r.url), cursorOf(r.url)])).toEqual([
      ["/photos", null],
      ["/photos", "1"],
      ["/photos", "2"],
    ]);
  });

  it("받는 중에 목록이 바뀌면 처음부터 다시 받는다", async () => {
    const list = pagedList(3, { changedAt: 2, failures: 2 });
    const server = await serve((r) => list(r.url));
    expect((await readAll(openClient(serverOf(server.url), COOKIE), "GET /photos/trash")).items).toEqual([{ n: 0 }, { n: 1 }, { n: 2 }]);
    expect(server.requests.filter((r) => cursorOf(r.url) === null)).toHaveLength(3);
  });

  it("세 번 다 바뀌면 받은 것을 버리고 멈춘다", async () => {
    const list = pagedList(3, { changedAt: 1, failures: 3 });
    const server = await serve((r) => list(r.url));
    const error = await failure(() => readAll(openClient(serverOf(server.url), COOKIE), "GET /photos"));
    expect(error.code).toBe("list_changed");
  });

  it("중간 쪽이 실패하면 받은 것을 버리고 멈춘다", async () => {
    const list = pagedList(3, { brokenAt: 1 });
    const server = await serve((r) => list(r.url));
    const error = await failure(() => readAll(openClient(serverOf(server.url), COOKIE), "GET /folders"));
    expect(error.status).toBe(500);
  });

  it("서버가 같은 다음 쪽을 다시 주면 끝없이 돌지 않고 멈춘다", async () => {
    const server = await serve(() => ({ body: { items: [{ n: 1 }], next_cursor: "same", revision: "r" } }));
    const error = await failure(() => readAll(openClient(serverOf(server.url), COOKIE), "GET /photos"));
    expect(error.message).toContain("같은 쪽");
    expect(server.requests).toHaveLength(2);
  });

  it("목록 모양이 아니면 멈춘다", async () => {
    const server = await serve(() => ({ body: { items: "x", next_cursor: null } }));
    await failure(() => readAll(openClient(serverOf(server.url), COOKIE), "GET /folders"));
  });
});
