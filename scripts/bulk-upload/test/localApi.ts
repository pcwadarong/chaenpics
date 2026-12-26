/**
 * 진짜 API를 이 컴퓨터에 띄운다(`wrangler dev --local`, 시험마다 따로 만든 저장 폴더와 빈 포트). staging과 prod에는 닿지 않는다.
 * 마이그레이션과 시드(앱과 같은 목데이터)를 넣고 띄운다. 끌 때는 띄운 프로세스 묶음(PID)만 끈다.
 *
 * `login: true`면 로컬 설정의 "localhost는 로그인 없이"(`LOCAL_DEV`)를 끄고 웹 쿠키와 Origin 검사를 서버 코드 그대로 거친다.
 * 쿠키 값은 시험용 비밀 값으로 서버와 같은 모양으로 만든다(`webSession`).
 */
import { type ChildProcess, execFile, spawn } from "node:child_process";
import { createHmac } from "node:crypto";
import { existsSync } from "node:fs";
import { mkdtemp } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const API = fileURLToPath(new URL("../../../api/", import.meta.url));
const WRANGLER = path.join(API, "node_modules", ".bin", "wrangler");
const run = promisify(execFile);

/**
 * api의 의존성(wrangler)이 깔린 맥에서만 돈다. 시드(api/seed/images.swift)가 목 사진을 macOS의 ImageIO와 AVFoundation으로
 * 만들어 리눅스 CI에서는 멈춘다(`localServer.test.ts`와 같은 조건).
 */
export const canRunLocalApi = existsSync(WRANGLER) && process.platform === "darwin";

/** 시험용 세션 비밀 값. 이 시험이 띄운 로컬 서버에만 넣는다. */
const TEST_SECRET = "local-test-session-secret-for-bulk-upload-only";

export type LocalApi = {
  url: string;
  /** 시험 폴더(저장 폴더가 이 아래). 끝나면 부른 쪽이 지운다. */
  base: string;
  /** 서버가 받는 웹 쿠키 값. `login`이 아니면 빈 글자. */
  cookie: string;
  log(): string;
  /** 시험 준비용 요청. 로그인이 켜져 있으면 쿠키와 Origin을 붙인다. */
  api(method: string, route: string, body?: unknown): Promise<{ status: number; body: Record<string, unknown> }>;
  stop(): Promise<void>;
};

/**
 * 서버의 `issueSession`(api/src/auth/session.ts)과 같은 모양의 웹 세션 값: base64url(JSON) + "." + base64url(HMAC-SHA256).
 * api 파일을 가져오면 이 패키지의 타입 검사에 api 타입이 딸려 와서 여기서 만든다. 모양이 바뀌면 서버가 401을 줘 시험이 알린다.
 */
function webSession(secret: string): string {
  const payload = Buffer.from(JSON.stringify({ c: "web", exp: Math.floor(Date.now() / 1000) + 30 * 24 * 60 * 60 })).toString("base64url");
  return `${payload}.${createHmac("sha256", secret).update(payload).digest("base64url")}`;
}

async function freePort(): Promise<number> {
  const server = createServer();
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as { port: number };
  await new Promise((resolve) => server.close(resolve));
  return port;
}

export async function startLocalApi({ login = false }: { login?: boolean } = {}): Promise<LocalApi> {
  const cookie = login ? webSession(TEST_SECRET) : "";
  const base = await mkdtemp(path.join(tmpdir(), "bulk-local-api-"));
  const persist = path.join(base, "state");
  await run(WRANGLER, ["d1", "migrations", "apply", "DB", "--local", "--persist-to", persist], { cwd: API, env: { ...process.env, CI: "1" } });
  await run(process.execPath, ["seed/run.ts", "--persist-to", persist], { cwd: API });
  let url = "";
  let dev: ChildProcess | undefined;
  let log = "";
  const headers = (json: boolean): Record<string, string> => ({
    ...(json ? { "content-type": "application/json" } : {}),
    ...(login ? { cookie: `__Host-session=${cookie}`, origin: url } : {}),
  });
  const stop = async () => {
    const running = dev;
    if (running?.pid !== undefined && running.exitCode === null) {
      const closed = new Promise((resolve) => running.once("close", resolve));
      process.kill(-running.pid, "SIGTERM");
      await Promise.race([closed, new Promise((resolve) => setTimeout(resolve, 10_000))]);
    }
  };

  // 빈 포트를 고른 뒤 wrangler가 잡기 전에 다른 시험의 wrangler가 가져갈 수 있다. 그때는 새 포트로 다시 띄운다.
  for (let attempt = 1; ; attempt++) {
    const port = await freePort();
    url = `http://127.0.0.1:${port}`;
    const vars = login ? ["--var", "LOCAL_DEV:0", "--var", `WEB_ORIGIN:${url}`, "--var", `SESSION_SECRET:${TEST_SECRET}`] : [];
    // 프로세스 묶음으로 띄워 끝날 때 그 묶음만 끈다(wrangler가 workerd를 자식으로 띄운다).
    const args = ["dev", "--local", "--ip", "127.0.0.1", "--port", String(port), "--inspector-port", String(await freePort()), "--persist-to", persist, ...vars];
    const child = spawn(WRANGLER, args, {
      cwd: API,
      detached: true,
      env: { ...process.env, CI: "1", WRANGLER_SEND_METRICS: "false" },
      stdio: ["ignore", "pipe", "pipe"],
    });
    dev = child;
    log = "";
    child.stdout!.on("data", (chunk) => (log += chunk));
    child.stderr!.on("data", (chunk) => (log += chunk));

    const deadline = Date.now() + 90_000;
    let ready = false;
    while (!ready) {
      ready = await fetch(`${url}/folders/inbox`, { headers: headers(false) }).then((r) => r.ok, () => false);
      if (ready) break;
      if (Date.now() > deadline || child.exitCode !== null) break;
      await new Promise((resolve) => setTimeout(resolve, 300));
    }
    if (ready) break;
    await stop();
    if (attempt < 3 && log.includes("Address already in use")) continue;
    throw new Error(`wrangler dev가 뜨지 않았다\n${log}`);
  }

  return {
    url,
    base,
    cookie,
    log: () => log,
    async api(method, route, body) {
      const response = await fetch(`${url}${route}`, { method, headers: headers(body !== undefined), body: body === undefined ? undefined : JSON.stringify(body) });
      return { status: response.status, body: (await response.json()) as Record<string, unknown> };
    },
    stop,
  };
}
