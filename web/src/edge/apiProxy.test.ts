import { describe, expect, it } from "vitest";
import { type ApiBinding, proxyToApi, toApiUrl } from "./apiProxy.ts";

const WEB = "https://web.example";

/** 받은 요청을 남기고 정해 둔 응답을 주는 가짜 api. */
function fakeApi(respond: () => Response = () => new Response("{}")) {
  const seen: Request[] = [];
  const api: ApiBinding = {
    fetch: async (request) => {
      seen.push(request);
      return respond();
    },
  };
  /** api가 받은 요청 하나. 받지 않았으면 테스트를 실패시킨다. */
  const sent = () => {
    expect(seen).toHaveLength(1);
    const [request] = seen;
    if (!request) throw new Error("api가 요청을 받지 않았어요");
    return request;
  };
  return { api, seen, sent };
}

describe("toApiUrl", () => {
  it.each([
    ["/api/photos", "/photos"],
    ["/api/photos/p1/thumb_sm", "/photos/p1/thumb_sm"],
    ["/api/folders?cursor=abc%3D&limit=50", "/folders?cursor=abc%3D&limit=50"],
    ["/api", "/"],
    ["/api/", "/"],
    ["/api/api/x", "/api/x"],
  ])("%s → %s", (path, expected) => {
    const url = toApiUrl(`${WEB}${path}`);
    expect(url && `${url.pathname}${url.search}`).toBe(expected);
  });

  it("keeps the host so a local api still sees localhost", () => {
    expect(toApiUrl("http://localhost:8788/api/folders")?.href).toBe("http://localhost:8788/folders");
  });

  it.each(["/apis", "/apix/photos", "/", "/index.html"])("does not forward %s", (path) => {
    expect(toApiUrl(`${WEB}${path}`)).toBeNull();
  });
});

describe("proxyToApi", () => {
  it("forwards method, body and headers including the cookie and origin", async () => {
    const { api, sent: received } = fakeApi();
    const body = JSON.stringify({ folder_id: "f1", photo_ids: ["p1"] });
    await proxyToApi(
      new Request(`${WEB}/api/photos/move?dry=1`, {
        method: "POST",
        body,
        headers: { "content-type": "application/json", cookie: "__Host-session=tok", origin: WEB, "x-custom": "1" },
      }),
      api,
    );

    const sent = received();
    expect(sent.url).toBe(`${WEB}/photos/move?dry=1`);
    expect(sent.method).toBe("POST");
    expect(await sent.text()).toBe(body);
    expect(sent.headers.get("cookie")).toBe("__Host-session=tok");
    expect(sent.headers.get("origin")).toBe(WEB);
    expect(sent.headers.get("content-type")).toBe("application/json");
    expect(sent.headers.get("x-custom")).toBe("1");
  });

  it.each(["GET", "HEAD", "PUT", "PATCH", "DELETE"])("keeps the %s method", async (method) => {
    const { api, sent } = fakeApi();
    const hasBody = method !== "GET" && method !== "HEAD";
    await proxyToApi(new Request(`${WEB}/api/photos/p1`, { method, body: hasBody ? "{}" : null }), api);
    expect(sent().method).toBe(method);
    if (hasBody) expect(await sent().text()).toBe("{}");
  });

  it("passes the authorization header through for the app-style bearer token", async () => {
    const { api, sent } = fakeApi();
    await proxyToApi(new Request(`${WEB}/api/folders`, { headers: { authorization: "Bearer t" } }), api);
    expect(sent().headers.get("authorization")).toBe("Bearer t");
  });

  it("returns every Set-Cookie unchanged", async () => {
    const session = "__Host-session=abc.def; Max-Age=2592000; Path=/; HttpOnly; Secure; SameSite=Strict";
    const other = "x=1; Path=/";
    const { api } = fakeApi(() => {
      const headers = new Headers({ "content-type": "application/json" });
      headers.append("set-cookie", session);
      headers.append("set-cookie", other);
      return new Response(JSON.stringify({ client: "web" }), { status: 200, headers });
    });

    const response = await proxyToApi(new Request(`${WEB}/api/auth/apple`, { method: "POST", body: "{}" }), api);
    expect(response.status).toBe(200);
    expect(response.headers.getSetCookie()).toEqual([session, other]);
    expect(await response.json()).toEqual({ client: "web" });
  });

  it("returns status and error bodies unchanged", async () => {
    const { api } = fakeApi(
      () => new Response('{"error":"origin_mismatch"}', { status: 403, headers: { "content-type": "application/json" } }),
    );
    const response = await proxyToApi(new Request(`${WEB}/api/photos/move`, { method: "POST", body: "{}" }), api);
    expect(response.status).toBe(403);
    expect(await response.text()).toBe('{"error":"origin_mismatch"}');
  });

  it("does not follow a redirect to a signed file address", async () => {
    const signed = "https://bucket.example/originals/x.jpg?X-Amz-Signature=s";
    const { api, sent } = fakeApi(() => new Response(null, { status: 302, headers: { location: signed } }));
    const response = await proxyToApi(new Request(`${WEB}/api/photos/p1/thumb_sm`), api);
    expect(sent().redirect).toBe("manual");
    expect(response.status).toBe(302);
    expect(response.headers.get("location")).toBe(signed);
  });

  it("answers 502 as JSON when the binding is missing", async () => {
    const response = await proxyToApi(new Request(`${WEB}/api/folders`), undefined);
    expect(response.status).toBe(502);
    expect(await response.json()).toEqual({ error: "api_unavailable" });
  });

  it("does not call the api for paths outside /api", async () => {
    const { api, seen } = fakeApi();
    const response = await proxyToApi(new Request(`${WEB}/apis/folders`), api);
    expect(response.status).toBe(404);
    expect(seen).toHaveLength(0);
  });
});
