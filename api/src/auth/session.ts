import type { Context, MiddlewareHandler } from "hono";
import { getCookie } from "hono/cookie";
import type { AppEnv, Env } from "../env.ts";
import { ApiError } from "../errors.ts";

/** 세션은 앱 것과 웹 것이 다르다. identity token의 `aud`로 정하고 갱신해도 바꾸지 않는다(docs/APPLE.md "조각 1의 규칙"). */
export type Client = "app" | "web";

export type Session = { client: Client; /** 만료 시각, 유닉스 초 */ exp: number };

const DAY_SECONDS = 24 * 60 * 60;

/** 마지막으로 쓴 뒤 이만큼 지나면 다시 로그인한다. 남은 기간이 절반 아래면 새 토큰을 준다. */
export const SESSION_SECONDS: Record<Client, number> = { app: 365 * DAY_SECONDS, web: 30 * DAY_SECONDS };

/** 앱은 `Authorization: Bearer`로 보내고, 새 토큰은 이 응답 헤더로 받는다. */
export const SESSION_HEADER = "X-Session-Token";

/** `__Host-`가 붙으면 브라우저가 `Secure`, `Path=/`, `Domain` 없음을 강제한다. 다른 하위 도메인이 덮어쓸 수 없다. */
export const SESSION_COOKIE = "__Host-session";

/** `openssl rand -base64 32`는 44자다. 이보다 짧은 비밀 값은 실수로 넣은 것으로 보고 쓰지 않는다. */
const MIN_SECRET_LENGTH = 32;

const LOCAL_HOSTS = ["localhost", "127.0.0.1"];
const SAFE_METHODS = new Set(["GET", "HEAD", "OPTIONS"]);

const utf8 = (text: string) => new TextEncoder().encode(text);

export function toBase64url(bytes: ArrayBuffer | Uint8Array): string {
  let binary = "";
  for (const byte of new Uint8Array(bytes)) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** 글자가 base64url이 아니면 `null`. */
export function fromBase64url(text: string): Uint8Array<ArrayBuffer> | null {
  if (!/^[A-Za-z0-9_-]*$/.test(text) || text.length % 4 === 1) return null;
  const binary = atob(text.replace(/-/g, "+").replace(/_/g, "/"));
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

/** 글자가 base64url JSON 객체가 아니면 `null`. */
export function decodeJsonPart(text: string): Record<string, unknown> | null {
  const bytes = fromBase64url(text);
  if (!bytes) return null;
  try {
    const value: unknown = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
    return typeof value === "object" && value !== null && !Array.isArray(value) ? (value as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

export async function sha256(text: string): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", utf8(text)));
}

/**
 * 비밀 값 비교. 둘 다 SHA-256으로 같은 길이로 만든 뒤 모든 바이트를 본다.
 * 처음 다른 글자에서 멈추는 `===`는 걸린 시간으로 몇 글자가 맞았는지 드러낸다.
 */
export async function sameSecret(given: string, expected: string | undefined): Promise<boolean> {
  if (!expected || expected.length < MIN_SECRET_LENGTH) return false;
  const [a, b] = await Promise.all([sha256(given), sha256(expected)]);
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i]! ^ b[i]!;
  return diff === 0;
}

async function hmacKey(secret: string | undefined): Promise<CryptoKey | null> {
  if (!secret || secret.length < MIN_SECRET_LENGTH) return null;
  return crypto.subtle.importKey("raw", utf8(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
}

/** `{c, exp}` JSON과 그 HMAC을 base64url로 이은 토큰. DB에 남기지 않는다. `SESSION_SECRET`을 바꾸면 모두 풀린다. */
export async function issueSession(secret: string | undefined, client: Client, now: number): Promise<string> {
  const key = await hmacKey(secret);
  if (!key) throw new ApiError(500, "session_not_configured");
  const payload = toBase64url(utf8(JSON.stringify({ c: client, exp: Math.floor(now / 1000) + SESSION_SECONDS[client] })));
  return `${payload}.${toBase64url(await crypto.subtle.sign("HMAC", key, utf8(payload)))}`;
}

/** 서명이 맞고, 기대한 쪽(앱, 웹)의 토큰이고, 만료 전이면 세션. 아니면 `null`. */
export async function readSession(token: string, secret: string | undefined, expected: Client, now: number): Promise<Session | null> {
  const key = await hmacKey(secret);
  const [payload, signature, ...rest] = token.split(".");
  if (!key || payload === undefined || signature === undefined || rest.length > 0) return null;
  const signatureBytes = fromBase64url(signature);
  // HMAC 검증(`verify`)은 시간이 일정한 비교로 한다.
  if (!signatureBytes || !(await crypto.subtle.verify("HMAC", key, signatureBytes, utf8(payload)))) return null;
  const claims = decodeJsonPart(payload);
  if (claims?.c !== expected || !Number.isSafeInteger(claims.exp)) return null;
  const exp = claims.exp as number;
  return exp * 1000 > now ? { client: expected, exp } : null;
}

/** 남은 기간이 절반 아래면 새 토큰을 준다. 앱은 6개월, 웹은 15일. */
export const needsRenewal = (session: Session, now: number) => session.exp * 1000 - now < (SESSION_SECONDS[session.client] * 1000) / 2;

export const sessionCookie = (token: string) =>
  `${SESSION_COOKIE}=${token}; Max-Age=${SESSION_SECONDS.web}; Path=/; HttpOnly; Secure; SameSite=Strict`;

/** 웹 로그아웃. 쿠키는 JS가 지울 수 없어서 서버가 같은 이름과 속성으로 비우고 바로 만료시킨다. */
export const clearedSessionCookie = `${SESSION_COOKIE}=; Max-Age=0; Path=/; HttpOnly; Secure; SameSite=Strict`;

/** 웹 로그아웃 경로. 이 응답에는 갱신한 쿠키를 붙이지 않는다. 붙이면 비운 쿠키 뒤에 새 쿠키가 와서 로그인이 남는다. */
export const SIGN_OUT_PATH = "/auth/logout";

/** 앱은 응답 본문이나 헤더로, 웹은 JS가 읽을 수 없는 쿠키로 받는다. */
export function deliverSession(c: Context<AppEnv>, client: Client, token: string) {
  if (client === "app") c.header(SESSION_HEADER, token);
  else c.header("Set-Cookie", sessionCookie(token), { append: true });
}

/** 웹 쿠키의 CSRF 두 번째 겹. 쓰기 요청은 `Origin`이 웹 뷰어의 출처와 같을 때만 받는다. */
export function requireWebOrigin(c: Context<AppEnv>) {
  if (SAFE_METHODS.has(c.req.method)) return;
  if (!c.env.WEB_ORIGIN || c.req.header("origin") !== c.env.WEB_ORIGIN) throw new ApiError(403, "origin_mismatch");
}

/** 로컬 설정(`LOCAL_DEV`)으로 띄운 서버에 localhost로 온 요청. 로그인 없이 받는다(api/README 첫 문단). */
export const isLocalDev = (env: Env, url: string) => env.LOCAL_DEV === "1" && LOCAL_HOSTS.includes(new URL(url).hostname);

const bearerToken = (header: string | undefined) => /^Bearer (\S+)$/.exec(header ?? "")?.[1];

/**
 * 모든 라우트 앞에서 세션을 확인한다. 로그인(`POST /auth/apple`)만 세션 없이 받고,
 * `BACKUP_TOKEN`은 `POST /backups` 하나만 통과한다. 세션이 절반 넘게 지났으면 응답에 새 토큰을 붙인다.
 */
export const requireSession: MiddlewareHandler<AppEnv> = async (c, next) => {
  if (isLocalDev(c.env, c.req.url)) return next();
  const { method, path } = c.req;
  if (method === "POST" && path === "/auth/apple") return next();

  const authorization = c.req.header("authorization");
  const bearer = bearerToken(authorization);
  if (bearer !== undefined && method === "POST" && path === "/backups" && (await sameSecret(bearer, c.env.BACKUP_TOKEN))) return next();

  const now = Date.now();
  // `Authorization`이 있으면 쿠키는 보지 않는다. 앱 토큰은 헤더로만, 웹 토큰은 쿠키로만 받는다.
  const cookie = authorization === undefined ? getCookie(c, SESSION_COOKIE) : undefined;
  const session =
    bearer !== undefined
      ? await readSession(bearer, c.env.SESSION_SECRET, "app", now)
      : cookie !== undefined
        ? await readSession(cookie, c.env.SESSION_SECRET, "web", now)
        : null;
  if (!session) throw new ApiError(401, "unauthorized");
  if (session.client === "web") requireWebOrigin(c);
  c.set("client", session.client);

  await next();
  const signingOut = method === "POST" && path === SIGN_OUT_PATH;
  if (!signingOut && needsRenewal(session, now)) deliverSession(c, session.client, await issueSession(c.env.SESSION_SECRET, session.client, now));
};
