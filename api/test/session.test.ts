import { Hono } from "hono";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { AppleKeys } from "../src/auth/apple.ts";
import {
  issueSession,
  needsRenewal,
  readSession,
  requireSession,
  SESSION_COOKIE,
  SESSION_HEADER,
  SESSION_SECONDS,
  sameSecret,
} from "../src/auth/session.ts";
import type { AppEnv, Env } from "../src/env.ts";
import { ApiError } from "../src/errors.ts";
import { auth } from "../src/routes/auth.ts";
import { BUNDLE_ID, claims, type FakeKey, fakeKey, NONCE, OWNER, SERVICES_ID, signToken } from "./fakeApple.ts";

const SECRET = "test-session-secret-0123456789-abcdefghij";
const BACKUP = "test-backup-token-0123456789-abcdefghijkl";
const WEB = "https://web.example.test";
const API = "https://api.example.test";

const NOW = Date.parse("2026-12-26T00:00:00Z");
const SECOND = 1000;
const DAY = 24 * 60 * 60 * SECOND;

const env = {
  APPLE_BUNDLE_ID: BUNDLE_ID,
  APPLE_SERVICES_ID: SERVICES_ID,
  WEB_ORIGIN: WEB,
  OWNER_APPLE_SUB: OWNER,
  SESSION_SECRET: SECRET,
  BACKUP_TOKEN: BACKUP,
} as Env;

let apple: FakeKey;
beforeAll(async () => {
  apple = await fakeKey("apple-kid-1");
});
afterEach(() => vi.useRealTimers());

describe("세션 토큰", () => {
  it("앱은 1년, 웹은 30일 뒤에 만료되고, 만료 시각이 되면 받지 않아야 한다", async () => {
    for (const [client, days] of [["app", 365], ["web", 30]] as const) {
      const token = await issueSession(SECRET, client, NOW);
      const end = NOW + days * DAY;
      expect(await readSession(token, SECRET, client, end - SECOND)).toEqual({ client, exp: end / 1000 });
      expect(await readSession(token, SECRET, client, end)).toBeNull();
    }
  });

  it("남은 기간이 정확히 절반이면 그대로 두고, 그보다 적으면 새로 줘야 한다", () => {
    for (const client of ["app", "web"] as const) {
      const exp = (NOW + SESSION_SECONDS[client] * SECOND) / 1000;
      const half = (SESSION_SECONDS[client] * SECOND) / 2;
      expect(needsRenewal({ client, exp }, NOW + half)).toBe(false);
      expect(needsRenewal({ client, exp }, NOW + half + SECOND)).toBe(true);
    }
    // 앱은 6개월 남짓(182.5일), 웹은 15일이 지나야 새로 준다.
    expect(needsRenewal({ client: "app", exp: (NOW + 365 * DAY) / 1000 }, NOW + 182 * DAY)).toBe(false);
    expect(needsRenewal({ client: "web", exp: (NOW + 30 * DAY) / 1000 }, NOW + 15 * DAY + SECOND)).toBe(true);
  });

  it("앱 토큰을 웹 쪽으로, 웹 토큰을 앱 쪽으로 받지 않아야 한다", async () => {
    expect(await readSession(await issueSession(SECRET, "app", NOW), SECRET, "web", NOW)).toBeNull();
    expect(await readSession(await issueSession(SECRET, "web", NOW), SECRET, "app", NOW)).toBeNull();
  });

  it("다른 키로 서명했거나 값을 바꾼 토큰은 받지 않아야 한다", async () => {
    const token = await issueSession(SECRET, "web", NOW);
    expect(await readSession(token, `${SECRET}-rotated`, "web", NOW)).toBeNull();
    const [, signature] = token.split(".");
    const longer = Buffer.from(JSON.stringify({ c: "web", exp: NOW / 1000 + 10 * 365 * 86400 })).toString("base64url");
    expect(await readSession(`${longer}.${signature}`, SECRET, "web", NOW)).toBeNull();
    expect(await readSession(`${token}.x`, SECRET, "web", NOW)).toBeNull();
    expect(await readSession("garbage", SECRET, "web", NOW)).toBeNull();
  });

  it("SESSION_SECRET이 비었거나 짧으면 만들지도 받지도 않아야 한다", async () => {
    const token = await issueSession(SECRET, "app", NOW);
    for (const secret of [undefined, "", "short-secret"]) {
      await expect(issueSession(secret, "app", NOW)).rejects.toBeInstanceOf(ApiError);
      expect(await readSession(token, secret, "app", NOW)).toBeNull();
    }
  });

  it("BACKUP_TOKEN은 글자가 모두 같을 때만 같고, 비었거나 짧으면 무엇도 같지 않아야 한다", async () => {
    expect(await sameSecret(BACKUP, BACKUP)).toBe(true);
    expect(await sameSecret(`${BACKUP}x`, BACKUP)).toBe(false);
    expect(await sameSecret(BACKUP.slice(0, -1), BACKUP)).toBe(false);
    expect(await sameSecret("", "")).toBe(false);
    expect(await sameSecret("", undefined)).toBe(false);
    expect(await sameSecret("short", "short")).toBe(false);
  });
});

/** index.ts와 같은 순서로 세션 확인과 로그인을 붙인 작은 앱. DB가 필요 없는 라우트만 둔다. */
function testApp(keys = new AppleKeys(async () => ({ keys: [apple.jwk] }), () => NOW)) {
  const app = new Hono<AppEnv>();
  app.use(requireSession);
  app.route("/auth", auth(keys));
  app.get("/folders", (c) => c.json({ ok: true }));
  app.post("/folders", (c) => c.json({ ok: true }, 201));
  app.post("/backups", (c) => c.json({ ok: true }, 201));
  app.post("/conflict", () => {
    throw new ApiError(409, "conflict");
  });
  app.notFound((c) => c.json({ error: "route_not_found" }, 404));
  app.onError((error, c) => (error instanceof ApiError ? c.json({ error: error.code }, error.status) : c.json({ error: "internal" }, 500)));
  return app;
}

async function call(path: string, init: RequestInit & { host?: string; envOverride?: Partial<Env> } = {}) {
  const { host = API, envOverride, ...rest } = init;
  const response = await testApp().request(`${host}${path}`, rest, { ...env, ...envOverride });
  return { status: response.status, body: (await response.json()) as Record<string, unknown>, headers: response.headers };
}

const bearer = (token: string) => ({ authorization: `Bearer ${token}` });
const cookie = (token: string) => ({ cookie: `${SESSION_COOKIE}=${token}` });

describe("로그인 POST /auth/apple", () => {
  const login = async (aud: string, headers: Record<string, string> = {}) =>
    call("/auth/apple", {
      method: "POST",
      headers: { "content-type": "application/json", ...headers },
      body: JSON.stringify({ identity_token: await signToken(apple, await claims(Date.now(), { aud })), nonce: NONCE }),
    });

  it("앱은 본문으로 1년짜리 앱 세션을 받아야 한다", async () => {
    const { status, body, headers } = await login(BUNDLE_ID);
    expect(status).toBe(200);
    expect(body.client).toBe("app");
    expect(headers.get("set-cookie")).toBeNull();
    expect(await readSession(body.session_token as string, SECRET, "app", Date.now() + 364 * DAY)).toMatchObject({ client: "app" });
  });

  it("웹은 HttpOnly, Secure, SameSite=Strict 쿠키로만 30일짜리 웹 세션을 받아야 한다", async () => {
    const { status, body, headers } = await login(SERVICES_ID, { origin: WEB });
    expect(status).toBe(200);
    expect(body).toEqual({ client: "web" });
    const setCookie = headers.get("set-cookie") ?? "";
    expect(setCookie).toMatch(new RegExp(`^${SESSION_COOKIE}=[\\w-]+\\.[\\w-]+; Max-Age=2592000; Path=/; HttpOnly; Secure; SameSite=Strict$`));
    const token = setCookie.split(";")[0]!.split("=")[1]!;
    expect(await readSession(token, SECRET, "web", Date.now() + 29 * DAY)).toMatchObject({ client: "web" });
  });

  it("웹 로그인은 Origin이 웹 뷰어와 다르거나 없으면 403이어야 한다", async () => {
    expect((await login(SERVICES_ID, { origin: "https://evil.example.test" })).status).toBe(403);
    expect((await login(SERVICES_ID)).status).toBe(403);
  });

  it("검사에서 걸리면 이유를 싣지 않고 401 login_rejected여야 한다", async () => {
    expect(await login("com.example.other")).toMatchObject({ status: 401, body: { error: "login_rejected" } });
  });

  it("OWNER_APPLE_SUB가 비어 있으면 401이고 세션을 주지 않아야 한다", async () => {
    vi.spyOn(console, "log").mockImplementation(() => {});
    const response = await call("/auth/apple", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ identity_token: await signToken(apple, await claims(Date.now())), nonce: NONCE }),
      envOverride: { OWNER_APPLE_SUB: "" },
    });
    expect(response).toMatchObject({ status: 401, body: { error: "login_rejected" } });
    expect(response.headers.get(SESSION_HEADER)).toBeNull();
    vi.restoreAllMocks();
  });

  it("nonce가 짧으면 받지 않아야 한다", async () => {
    const response = await call("/auth/apple", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ identity_token: "x.y.z", nonce: "short" }),
    });
    expect(response.status).toBe(400);
  });
});

describe("세션 확인", () => {
  it("세션이 없거나 틀리면 401이어야 한다", async () => {
    expect(await call("/folders")).toMatchObject({ status: 401, body: { error: "unauthorized" } });
    expect((await call("/folders", { headers: bearer("garbage") })).status).toBe(401);
    expect((await call("/folders", { headers: { authorization: "Bearer local" } })).status).toBe(401);
    expect((await call("/folders", { headers: cookie("garbage") })).status).toBe(401);
  });

  it("앱 토큰은 헤더로만, 웹 토큰은 쿠키로만 받아야 한다", async () => {
    const app = await issueSession(SECRET, "app", Date.now());
    const web = await issueSession(SECRET, "web", Date.now());
    expect((await call("/folders", { headers: bearer(app) })).status).toBe(200);
    expect((await call("/folders", { headers: cookie(web) })).status).toBe(200);
    expect((await call("/folders", { headers: cookie(app) })).status).toBe(401);
    expect((await call("/folders", { headers: bearer(web) })).status).toBe(401);
    // Authorization이 있으면 틀렸어도 쿠키로 넘어가지 않는다.
    expect((await call("/folders", { headers: { ...bearer("garbage"), ...cookie(web) } })).status).toBe(401);
  });

  it("SESSION_SECRET을 바꾸면 전에 준 세션을 모두 받지 않아야 한다", async () => {
    const token = await issueSession(SECRET, "app", Date.now());
    expect((await call("/folders", { headers: bearer(token), envOverride: { SESSION_SECRET: `${SECRET}-rotated` } })).status).toBe(401);
  });

  it("만료 시각이 지난 세션은 401이어야 한다", async () => {
    vi.useFakeTimers({ now: NOW, toFake: ["Date"] });
    const token = await issueSession(SECRET, "web", NOW);
    vi.setSystemTime(NOW + 30 * DAY - SECOND);
    expect((await call("/folders", { headers: cookie(token) })).status).toBe(200);
    vi.setSystemTime(NOW + 30 * DAY);
    expect((await call("/folders", { headers: cookie(token) })).status).toBe(401);
  });
});

describe("세션 갱신", () => {
  it("앱은 절반이 지나기 전에는 그대로, 지나면 응답 헤더로 같은 앱 세션을 새로 받아야 한다", async () => {
    vi.useFakeTimers({ now: NOW, toFake: ["Date"] });
    const token = await issueSession(SECRET, "app", NOW);

    vi.setSystemTime(NOW + 182 * DAY);
    expect((await call("/folders", { headers: bearer(token) })).headers.get(SESSION_HEADER)).toBeNull();

    vi.setSystemTime(NOW + 183 * DAY);
    const renewed = (await call("/folders", { headers: bearer(token) })).headers.get(SESSION_HEADER);
    expect(await readSession(renewed!, SECRET, "app", NOW + 183 * DAY)).toEqual({ client: "app", exp: (NOW + 183 * DAY + 365 * DAY) / 1000 });
  });

  it("웹은 15일이 지나면 Set-Cookie로 30일짜리 웹 세션을 새로 받고, 1년짜리가 되지 않아야 한다", async () => {
    vi.useFakeTimers({ now: NOW, toFake: ["Date"] });
    const token = await issueSession(SECRET, "web", NOW);

    vi.setSystemTime(NOW + 15 * DAY);
    expect((await call("/folders", { headers: cookie(token) })).headers.get("set-cookie")).toBeNull();

    vi.setSystemTime(NOW + 15 * DAY + SECOND);
    const response = await call("/folders", { headers: cookie(token) });
    expect(response.headers.get(SESSION_HEADER)).toBeNull();
    const setCookie = response.headers.get("set-cookie") ?? "";
    expect(setCookie).toContain("; HttpOnly; Secure; SameSite=Strict");
    const renewed = setCookie.split(";")[0]!.split("=")[1]!;
    expect(await readSession(renewed, SECRET, "web", NOW + 15 * DAY + SECOND)).toEqual({ client: "web", exp: (NOW + 45 * DAY + SECOND) / 1000 });
  });

  it("라우트가 거절한 응답에도 세션이 맞으면 새 토큰을 붙여야 한다", async () => {
    vi.useFakeTimers({ now: NOW, toFake: ["Date"] });
    const token = await issueSession(SECRET, "app", NOW);
    vi.setSystemTime(NOW + 200 * DAY);
    for (const [path, status] of [["/conflict", 409], ["/missing", 404]] as const) {
      const response = await call(path, { method: "POST", headers: bearer(token) });
      expect(response.status).toBe(status);
      expect(response.headers.get(SESSION_HEADER)).not.toBeNull();
    }
  });
});

describe("웹 쓰기 요청의 Origin", () => {
  it("웹 세션의 쓰기는 Origin이 웹 뷰어와 같을 때만 받아야 한다", async () => {
    const web = cookie(await issueSession(SECRET, "web", Date.now()));
    expect((await call("/folders", { method: "POST", headers: { ...web, origin: WEB } })).status).toBe(201);
    expect(await call("/folders", { method: "POST", headers: { ...web, origin: "https://evil.example.test" } })).toMatchObject({
      status: 403,
      body: { error: "origin_mismatch" },
    });
    expect((await call("/folders", { method: "POST", headers: web })).status).toBe(403);
    // 읽기는 Origin을 보지 않는다.
    expect((await call("/folders", { headers: web })).status).toBe(200);
  });

  it("WEB_ORIGIN이 비어 있으면 웹 세션의 쓰기를 모두 거절해야 한다", async () => {
    const web = cookie(await issueSession(SECRET, "web", Date.now()));
    expect((await call("/folders", { method: "POST", headers: { ...web, origin: "" }, envOverride: { WEB_ORIGIN: "" } })).status).toBe(403);
  });

  it("앱 세션의 쓰기는 Origin 없이 받아야 한다", async () => {
    expect((await call("/folders", { method: "POST", headers: bearer(await issueSession(SECRET, "app", Date.now())) })).status).toBe(201);
  });
});

describe("웹 로그아웃 POST /auth/logout", () => {
  const logout = (headers: Record<string, string>) => call("/auth/logout", { method: "POST", headers });

  it("이 브라우저의 쿠키를 같은 속성으로 비우고 바로 만료시켜야 한다", async () => {
    const web = cookie(await issueSession(SECRET, "web", Date.now()));
    const response = await logout({ ...web, origin: WEB });
    expect([response.status, response.body]).toEqual([200, { signed_out: true }]);
    expect(response.headers.get("set-cookie")).toBe(`${SESSION_COOKIE}=; Max-Age=0; Path=/; HttpOnly; Secure; SameSite=Strict`);
  });

  it("갱신할 때가 된 세션이어도 새 쿠키를 붙이지 않아야 한다", async () => {
    // 비운 쿠키 뒤에 새 쿠키가 오면 브라우저는 뒤의 것을 남겨 로그아웃이 되지 않는다.
    vi.useFakeTimers({ now: NOW, toFake: ["Date"] });
    const web = cookie(await issueSession(SECRET, "web", NOW));
    vi.setSystemTime(NOW + 20 * DAY);
    expect((await call("/folders", { headers: web })).headers.get("set-cookie")).not.toBeNull();
    const response = await logout({ ...web, origin: WEB });
    expect(response.status).toBe(200);
    expect(response.headers.get("set-cookie")).toBe(`${SESSION_COOKIE}=; Max-Age=0; Path=/; HttpOnly; Secure; SameSite=Strict`);
  });

  it("Origin이 웹 뷰어와 다르거나 세션이 없으면 비우지 않아야 한다", async () => {
    const web = cookie(await issueSession(SECRET, "web", Date.now()));
    for (const [headers, status] of [
      [{ ...web, origin: "https://evil.example.test" }, 403],
      [web, 403],
      [{ origin: WEB }, 401],
    ] as const) {
      const response = await logout(headers);
      expect(response.status).toBe(status);
      expect(response.headers.get("set-cookie")).toBeNull();
    }
  });

  it("앱 세션에는 쿠키도 새 토큰도 주지 않아야 한다", async () => {
    vi.useFakeTimers({ now: NOW, toFake: ["Date"] });
    const app = bearer(await issueSession(SECRET, "app", NOW));
    vi.setSystemTime(NOW + 200 * DAY);
    const response = await logout(app);
    expect(response.status).toBe(200);
    expect(response.headers.get("set-cookie")).toBeNull();
    expect(response.headers.get(SESSION_HEADER)).toBeNull();
  });
});

describe("BACKUP_TOKEN", () => {
  it("POST /backups 하나만 통과해야 한다", async () => {
    expect((await call("/backups", { method: "POST", headers: bearer(BACKUP) })).status).toBe(201);
    expect((await call("/folders", { headers: bearer(BACKUP) })).status).toBe(401);
    expect((await call("/folders", { method: "POST", headers: bearer(BACKUP) })).status).toBe(401);
    expect((await call("/backups", { headers: bearer(BACKUP) })).status).toBe(401);
    expect((await call("/backups/", { method: "POST", headers: bearer(BACKUP) })).status).toBe(401);
  });

  it("값이 다르거나 비어 있으면 통과하지 않아야 한다", async () => {
    expect((await call("/backups", { method: "POST", headers: bearer(`${BACKUP}x`) })).status).toBe(401);
    expect((await call("/backups", { method: "POST", headers: bearer(BACKUP), envOverride: { BACKUP_TOKEN: "" } })).status).toBe(401);
  });

  it("세션 키로 BACKUP_TOKEN을 대신할 수 없어야 한다", async () => {
    expect((await call("/backups", { method: "POST", headers: bearer(SECRET), envOverride: { BACKUP_TOKEN: BACKUP } })).status).toBe(401);
  });
});

describe("로컬 개발", () => {
  it("LOCAL_DEV가 있을 때 localhost로 온 요청은 로그인 없이 받아야 한다", async () => {
    for (const host of ["http://localhost:8787", "http://127.0.0.1:8787"]) {
      expect((await call("/folders", { host, envOverride: { LOCAL_DEV: "1" } })).status).toBe(200);
      expect((await call("/folders", { host, headers: { authorization: "Bearer local" }, envOverride: { LOCAL_DEV: "1" } })).status).toBe(200);
    }
  });

  it("LOCAL_DEV가 없으면 localhost여도 세션이 있어야 한다", async () => {
    expect((await call("/folders", { host: "http://localhost:8787" })).status).toBe(401);
  });

  it("LOCAL_DEV가 있어도 localhost가 아니면 세션이 있어야 한다", async () => {
    expect((await call("/folders", { envOverride: { LOCAL_DEV: "1" } })).status).toBe(401);
  });
});
