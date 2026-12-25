import { Hono } from "hono";
import { z } from "zod";
import { type AppleKeys, verifyIdentityToken } from "../auth/apple.ts";
import { deliverSession, issueSession, requireWebOrigin } from "../auth/session.ts";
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
 */
export const auth = (keys: AppleKeys) =>
  new Hono<AppEnv>().post("/apple", async (c) => {
    const { identity_token, nonce } = await parseBody(c.req.raw, login);
    const now = Date.now();
    const verdict = await verifyIdentityToken(identity_token, { nonce, env: c.env, keys, now });
    if ("rejected" in verdict) throw new ApiError(401, "login_rejected");
    if (verdict.client === "web") requireWebOrigin(c);
    const token = await issueSession(c.env.SESSION_SECRET, verdict.client, now);
    if (verdict.client === "app") return c.json({ client: "app", session_token: token });
    deliverSession(c, "web", token);
    return c.json({ client: "web" });
  });
