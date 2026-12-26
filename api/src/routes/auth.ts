import { Hono } from "hono";
import { z } from "zod";
import { type AppleKeys, logRejection, verifyIdentityToken } from "../auth/apple.ts";
import { clearedSessionCookie, deliverSession, issueSession, requireWebOrigin } from "../auth/session.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { parseBody } from "../validate.ts";

/** Apple의 identity token은 1KB 안팎이다. 넉넉히 두되 큰 본문을 해시하거나 풀지 않게 막는다. */
const login = z.strictObject({
  identity_token: z.string().min(1).max(8_192),
  /** 로그인마다 새로 만든 값. 짧은 값은 추측할 수 있어서 받지 않는다. */
  nonce: z.string().min(16).max(256),
});

/**
 * Sign in with Apple로 받은 토큰을 세션으로 바꾼다. 세션 없이 받는 유일한 라우트다(session.ts).
 * 앱은 본문의 `session_token`을 Keychain에 두고, 웹은 쿠키로 받는다. 어긋난 이유는 응답에 싣지 않는다.
 * 대신 어느 검사에서 걸렸는지 코드값 하나만 Worker 로그에 남긴다(`logRejection`).
 */
export const auth = (keys: AppleKeys) =>
  new Hono<AppEnv>().post("/apple", async (c) => {
    const { identity_token, nonce } = await parseBody(c.req.raw, login);
    const now = Date.now();
    const verdict = await verifyIdentityToken(identity_token, { nonce, env: c.env, keys, now });
    if ("rejected" in verdict) {
      logRejection(verdict.rejected);
      throw new ApiError(401, "login_rejected");
    }
    if (verdict.client === "web") requireWebOrigin(c);
    const token = await issueSession(c.env.SESSION_SECRET, verdict.client, now);
    if (verdict.client === "app") return c.json({ client: "app", session_token: token });
    deliverSession(c, "web", token);
    return c.json({ client: "web" });
  })
  /**
   * 웹 로그아웃. 이 브라우저의 쿠키만 비운다. 서명 토큰이라 서버에서 끊을 것이 없다(docs/APPLE.md "정한 것").
   * 세션이 있어야 닿고(session.ts), 웹 세션이면 쓰기 요청처럼 `Origin`도 맞아야 한다. 앱은 Keychain에서 지우므로 부르지 않는다.
   */
  .post("/logout", (c) => {
    if (c.get("client") === "web") c.header("Set-Cookie", clearedSessionCookie, { append: true });
    return c.json({ signed_out: true });
  });
