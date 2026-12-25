import { describe, expect, it } from "vitest";
import { issueSession, SESSION_COOKIE } from "../src/auth/session.ts";
import { useServer } from "./server.ts";

// 시험에서만 쓰는 가짜 값이다. 실제 기기 토큰이 아니다.
const SECRET = "test-session-secret-0123456789-abcdefghij";
const TOKEN = "ab".repeat(32);
const OTHER_TOKEN = "cd".repeat(32);
const ID = "0f8fad5b-d9cb-469f-a165-70867728950e";
const OTHER_ID = "7c9e6679-7425-40de-944b-e07fc1f90ae7";

const WEB = "https://web.example.test";
const server = useServer({ secrets: { SESSION_SECRET: SECRET, WEB_ORIGIN: WEB } });

const body = (overrides: Record<string, unknown> = {}) => ({
  apns_token: TOKEN,
  apns_env: "sandbox",
  notify_backup: true,
  notify_blog_waiting: false,
  ...overrides,
});

/** 배포한 서버처럼 localhost가 아닌 주소로 보낸다. 로컬 설정의 localhost는 세션 없이 받아서다. */
const deployed = async (method: string, path: string, headers: Record<string, string>, payload?: unknown) => {
  const response = await server.fetch(`https://api.example.test${path}`, {
    method,
    headers: { "content-type": "application/json", ...headers },
    body: payload === undefined ? undefined : JSON.stringify(payload),
  });
  return { status: response.status, body: (await response.json()) as Record<string, unknown> };
};

const rows = async () => {
  const { DB } = await server.env();
  const { results } = await DB.prepare("SELECT * FROM devices ORDER BY id").all();
  return results;
};

describe("기기 등록 POST /devices/:id", () => {
  it("세션이 없으면 등록도 지우기도 401이어야 한다", async () => {
    expect(await deployed("POST", `/devices/${ID}`, {}, body())).toEqual({ status: 401, body: { error: "unauthorized" } });
    expect(await deployed("POST", `/devices/${ID}/remove`, {}, {})).toEqual({ status: 401, body: { error: "unauthorized" } });
    expect(await rows()).toEqual([]);
  });

  it("앱 세션으로 등록하면 토큰 없이 등록한 값을 돌려주고 한 줄을 남겨야 한다", async () => {
    const authorization = `Bearer ${await issueSession(SECRET, "app", Date.now())}`;
    const { status, body: response } = await deployed("POST", `/devices/${ID}`, { authorization }, body());
    expect(status).toBe(200);
    expect(response.device).toEqual({
      id: ID,
      apns_env: "sandbox",
      notify_backup: true,
      notify_blog_waiting: false,
      updated_at: expect.stringMatching(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/),
    });
    expect(JSON.stringify(response)).not.toContain(TOKEN);
    expect(await rows()).toEqual([expect.objectContaining({ id: ID, apns_token: TOKEN, apns_env: "sandbox", notify_backup: 1, notify_blog_waiting: 0 })]);
  });

  it("웹 세션은 Origin이 맞아도 기기를 등록하거나 지울 수 없어야 한다", async () => {
    await server.request("POST", `/devices/${ID}`, body());
    const headers = { cookie: `${SESSION_COOKIE}=${await issueSession(SECRET, "web", Date.now())}`, origin: WEB };
    const refused = { status: 403, body: { error: "app_session_required" } };
    expect(await deployed("POST", `/devices/${ID}`, headers, body({ notify_backup: false }))).toEqual(refused);
    expect(await deployed("POST", `/devices/${ID}/remove`, headers, {})).toEqual(refused);
    expect(await rows()).toEqual([expect.objectContaining({ id: ID, notify_backup: 1 })]);
  });

  it("같은 id로 다시 보내면 한 줄을 고치고, 토큰이 바뀌어도 줄이 늘지 않아야 한다", async () => {
    expect((await server.request("POST", `/devices/${ID}`, body())).status).toBe(200);
    const updated = await server.request("POST", `/devices/${ID}`, body({ apns_token: OTHER_TOKEN, notify_backup: false, notify_blog_waiting: true }));
    expect(updated.status).toBe(200);
    expect(updated.body.device).toMatchObject({ notify_backup: false, notify_blog_waiting: true });
    expect(await rows()).toEqual([expect.objectContaining({ id: ID, apns_token: OTHER_TOKEN, notify_backup: 0, notify_blog_waiting: 1 })]);
  });

  it("다른 id가 같은 토큰을 보내면 옛 줄을 지워 같은 토큰은 한 줄만 남아야 한다", async () => {
    await server.request("POST", `/devices/${ID}`, body());
    // 대문자로 보내도 같은 토큰이다.
    expect((await server.request("POST", `/devices/${OTHER_ID.toUpperCase()}`, body({ apns_token: TOKEN.toUpperCase() }))).status).toBe(200);
    expect(await rows()).toEqual([expect.objectContaining({ id: OTHER_ID, apns_token: TOKEN })]);
  });

  it("환경 값이 sandbox, production 밖이거나 값이 빠지면 400이고 아무것도 남기지 않아야 한다", async () => {
    for (const bad of [
      body({ apns_env: "development" }),
      body({ apns_env: "Sandbox" }),
      body({ apns_token: "not-hex".padEnd(64, "x") }),
      body({ apns_token: "ab".repeat(16) }),
      body({ notify_backup: "yes" }),
      { apns_token: TOKEN, apns_env: "sandbox", notify_backup: true },
      body({ extra: 1 }),
    ]) {
      const response = await server.request("POST", `/devices/${ID}`, bad);
      expect([JSON.stringify(bad), response.status, response.body.error]).toEqual([JSON.stringify(bad), 400, "invalid_body"]);
    }
    expect((await server.request("POST", "/devices/not-a-uuid", body())).body).toEqual({ error: "invalid_device_id" });
    expect(await rows()).toEqual([]);
  });

  it("production 토큰도 받아야 한다", async () => {
    expect((await server.request("POST", `/devices/${ID}`, body({ apns_env: "production" }))).body.device.apns_env).toBe("production");
  });
});

describe("기기 지우기 POST /devices/:id/remove", () => {
  it("앱 세션으로 이 기기만 지우고, 없는 id도 200이어야 한다", async () => {
    await server.request("POST", `/devices/${ID}`, body());
    await server.request("POST", `/devices/${OTHER_ID}`, body({ apns_token: OTHER_TOKEN }));
    const authorization = `Bearer ${await issueSession(SECRET, "app", Date.now())}`;
    expect(await deployed("POST", `/devices/${ID.toUpperCase()}/remove`, { authorization }, {})).toEqual({ status: 200, body: { removed: true } });
    expect(await deployed("POST", `/devices/${ID}/remove`, { authorization }, {})).toEqual({ status: 200, body: { removed: false } });
    expect(await rows()).toEqual([expect.objectContaining({ id: OTHER_ID })]);
  });
});
