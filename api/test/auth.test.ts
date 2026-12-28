import { describe, expect, it } from "vitest";
import { issueSession, SESSION_COOKIE } from "../src/auth/session.ts";
import { type Json, useServer } from "./server.ts";

// 시험에서만 쓰는 가짜 값이다.
const SECRET = "test-session-secret-0123456789-abcdefghij";
const BACKUP = "test-backup-token-0123456789-abcdefghijkl";

const server = useServer({ secrets: { SESSION_SECRET: SECRET, BACKUP_TOKEN: BACKUP } });

/** 배포한 서버처럼 localhost가 아닌 주소로 보낸다. */
const deployed = (path: string, init: { method?: string; headers?: Record<string, string>; body?: string; redirect?: "manual" } = {}) =>
  server.fetch(`https://api.example.test${path}`, init);

describe("Worker의 로그인 확인", () => {
  it("localhost가 아닌 주소는 세션이 없으면 모든 라우트가 401이어야 한다", async () => {
    for (const [method, path] of [["GET", "/folders"], ["GET", "/photos"], ["GET", "/sync"], ["POST", "/backups"], ["GET", "/photos/photo-01/original"], ["GET", "/nowhere"]]) {
      const response = await deployed(path!, { method, redirect: "manual" });
      expect([path, response.status, await response.json()]).toEqual([path, 401, { error: "unauthorized" }]);
    }
  });

  it("앱 세션으로 목록을 읽을 수 있어야 한다", async () => {
    const token = await issueSession(SECRET, "app", Date.now());
    const response = await deployed("/folders", { headers: { authorization: `Bearer ${token}` } });
    expect(response.status).toBe(200);
    expect(((await response.json()) as Json).items.length).toBeGreaterThan(0);
  });

  it("바뀐 것만 받기도 앱 세션은 헤더로, 웹 세션은 쿠키로 읽을 수 있어야 한다", async () => {
    const app = { authorization: `Bearer ${await issueSession(SECRET, "app", Date.now())}` };
    const web = { cookie: `${SESSION_COOKIE}=${await issueSession(SECRET, "web", Date.now())}` };
    for (const headers of [app, web]) {
      const response = await deployed("/sync", { headers });
      expect(response.status).toBe(200);
      expect(typeof ((await response.json()) as Json).token).toBe("string");
    }
  });

  it("웹 세션은 쿠키로 읽을 수 있고, WEB_ORIGIN이 비어 있는 동안은 쓰기를 거절해야 한다", async () => {
    const headers = { cookie: `${SESSION_COOKIE}=${await issueSession(SECRET, "web", Date.now())}` };
    expect((await deployed("/folders", { headers })).status).toBe(200);
    const write = await deployed("/folders", {
      method: "POST",
      headers: { ...headers, origin: "https://api.example.test", "content-type": "application/json" },
      body: JSON.stringify({ name: "새 폴더", parent_id: null }),
    });
    expect([write.status, await write.json()]).toEqual([403, { error: "origin_mismatch" }]);
  });

  it("BACKUP_TOKEN은 백업 기록만 남기고 다른 라우트는 열지 않아야 한다", async () => {
    const headers = { authorization: `Bearer ${BACKUP}`, "content-type": "application/json" };
    const recorded = await deployed("/backups", { method: "POST", headers, body: "{}" });
    expect(recorded.status).toBe(201);
    expect((await deployed("/folders", { headers })).status).toBe(401);
    expect((await deployed("/photos/trash", { method: "POST", headers, body: JSON.stringify({ photo_ids: ["photo-01"] }) })).status).toBe(401);
  });

  it("Apple 로그인은 세션 없이 닿고, 맞지 않는 토큰은 Apple에 묻기 전에 거절해야 한다", async () => {
    const response = await deployed("/auth/apple", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ identity_token: "not-a-token", nonce: "test-nonce-0123456789abcdef" }),
    });
    expect([response.status, await response.json()]).toEqual([401, { error: "login_rejected" }]);
  });

  it("로컬 설정의 localhost는 지금처럼 로그인 없이 받아야 한다", async () => {
    expect((await server.request("GET", "/folders")).status).toBe(200);
  });
});
