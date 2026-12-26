import { describe, expect, it } from "vitest";
import {
  appleFailure,
  appleSuccess,
  createLoginAttempts,
  exchangeIdentityToken,
  LOGIN_PATH,
  LOGOUT_PATH,
  NOTICE_TEXT,
  rememberExpired,
  signOut,
  takeExpired,
  watchUnauthorized,
} from "./login.ts";
import { newLoginNonce, sha256Hex } from "./nonce.ts";

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

/** 부른 요청을 남기고 정해 둔 응답을 주는 fetch. */
function fakeFetch(answer: (url: string, init: RequestInit | undefined) => Response | Promise<Response>) {
  const calls: { url: string; init: RequestInit | undefined }[] = [];
  const send = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input);
    calls.push({ url, init });
    return answer(url, init);
  }) as typeof fetch;
  return { send, calls };
}

describe("nonce", () => {
  it("로그인마다 다른 64자 값을 만들고, Apple에는 그 SHA-256 16진수 소문자를 넘겨야 한다", async () => {
    const first = await newLoginNonce();
    const second = await newLoginNonce();
    expect(first.raw).toMatch(/^[0-9a-f]{64}$/);
    expect(first.raw).not.toBe(second.raw);
    expect(first.hashed).toBe(await sha256Hex(first.raw));
    expect(first.hashed).toMatch(/^[0-9a-f]{64}$/);
  });

  it("서버와 같은 해시를 만들어야 한다", async () => {
    // SHA-256("abc")의 표준 시험값(FIPS 180-2). 서버(api/src/auth/apple.ts)도 같은 해시를 16진수 소문자로 견준다.
    expect(await sha256Hex("abc")).toBe("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  });
});

describe("Apple 창의 결과", () => {
  it("성공이면 토큰과 state를, 토큰이 비면 실패로 읽어야 한다", () => {
    expect(appleSuccess({ authorization: { id_token: "id.token.sig", code: "c", state: "s1" } })).toEqual({
      kind: "token",
      identityToken: "id.token.sig",
      state: "s1",
    });
    expect(appleSuccess({ authorization: { id_token: "id.token.sig" } })).toEqual({
      kind: "token",
      identityToken: "id.token.sig",
      state: undefined,
    });
    expect(appleSuccess({ authorization: { id_token: "" } })).toEqual({ kind: "failed" });
    expect(appleSuccess(null)).toEqual({ kind: "failed" });
  });

  it("사용자가 창을 닫은 것은 취소로, 그 밖의 실패는 실패로 읽어야 한다", () => {
    expect(appleFailure({ error: "popup_closed_by_user" })).toEqual({ kind: "canceled" });
    expect(appleFailure({ error: "user_cancelled_authorize" })).toEqual({ kind: "canceled" });
    expect(appleFailure({ error: "invalid_request" })).toEqual({ kind: "failed" });
    expect(appleFailure(undefined)).toEqual({ kind: "failed" });
  });
});

describe("토큰을 세션으로 바꾸기", () => {
  it("원래 nonce와 토큰을 JSON으로 같은 출처의 로그인 주소에 보내야 한다", async () => {
    const { send, calls } = fakeFetch(() => json(200, { client: "web" }));
    await expect(exchangeIdentityToken(send, "id.token.sig", "raw-nonce-0123456789")).resolves.toBe("signedIn");
    expect(calls).toHaveLength(1);
    expect(calls[0]?.url).toBe(LOGIN_PATH);
    expect(calls[0]?.init?.method).toBe("POST");
    expect(calls[0]?.init?.credentials).toBe("same-origin");
    expect(JSON.parse(String(calls[0]?.init?.body))).toEqual({ identity_token: "id.token.sig", nonce: "raw-nonce-0123456789" });
  });

  it.each([
    ["401이면 들어올 수 없는 계정", () => json(401, { error: "login_rejected" }), "rejected"],
    ["5xx면 서버에 닿지 못함", () => json(500, { error: "internal" }), "unreachable"],
    ["프록시가 Worker를 못 찾으면(502) 서버에 닿지 못함", () => json(502, { error: "api_unavailable" }), "unreachable"],
    ["네트워크 오류면 서버에 닿지 못함", () => Promise.reject(new TypeError("Failed to fetch")), "unreachable"],
    ["Origin이 다르다는 403이면 실패", () => json(403, { error: "origin_mismatch" }), "failed"],
    ["200인데 웹 세션이 아니면 실패", () => json(200, { client: "app", session_token: "x" }), "failed"],
    ["200인데 JSON이 아니면 실패", () => new Response("<html>", { status: 200 }), "failed"],
  ] as const)("%s", async (_, answer, expected) => {
    const { send } = fakeFetch(answer);
    await expect(exchangeIdentityToken(send, "id.token.sig", "raw-nonce-0123456789")).resolves.toBe(expected);
  });

  it("안내 문구는 앱과 같고, 시안의 두 경우는 시안 그대로여야 한다", () => {
    expect(NOTICE_TEXT.unreachable).toEqual({ title: "로그인하지 못했어요", detail: "서버에 닿지 못했어요. 다시 눌러 주세요" });
    expect(NOTICE_TEXT.rejected).toEqual({ title: "이 Apple 계정은 들어올 수 없어요", detail: "다른 계정으로 로그인해 주세요" });
    expect(NOTICE_TEXT.expired).toEqual({ title: "로그인이 풀렸어요", detail: "다시 로그인해 주세요" });
  });
});

describe("로그인 시도", () => {
  const nonces = () => {
    let n = 0;
    return async () => {
      n += 1;
      return { raw: `raw-${n}`, hashed: `hashed-${n}` };
    };
  };
  const states = () => {
    let n = 0;
    return () => `state-${++n}`;
  };

  it("Apple에는 해시를, 서버에는 같은 시도의 원래 값을 보내야 한다", async () => {
    const sent: [string, string][] = [];
    const attempts = createLoginAttempts({
      makeNonce: nonces(),
      makeState: states(),
      exchange: async (token, nonce) => {
        sent.push([token, nonce]);
        return "signedIn";
      },
    });
    expect(await attempts.prepare()).toEqual({ nonce: "hashed-1", state: "state-1" });
    await expect(attempts.finish({ kind: "token", identityToken: "t1", state: "state-1" })).resolves.toBe("signedIn");
    expect(sent).toEqual([["t1", "raw-1"]]);
  });

  it("한 번 쓴 nonce는 다시 쓰지 않고, 다음 시도는 새 값으로 준비해야 한다", async () => {
    const sent: string[] = [];
    const attempts = createLoginAttempts({
      makeNonce: nonces(),
      makeState: states(),
      exchange: async (_, nonce) => {
        sent.push(nonce);
        return "rejected";
      },
    });
    await attempts.prepare();
    await expect(attempts.finish({ kind: "token", identityToken: "t1", state: "state-1" })).resolves.toBe("rejected");
    // 같은 응답이 한 번 더 와도 준비한 시도가 없어 보내지 않는다.
    await expect(attempts.finish({ kind: "token", identityToken: "t1", state: "state-1" })).resolves.toBe("ignored");
    expect(await attempts.prepare()).toEqual({ nonce: "hashed-2", state: "state-2" });
    await attempts.finish({ kind: "token", identityToken: "t2", state: "state-2" });
    expect(sent).toEqual(["raw-1", "raw-2"]);
  });

  it("state가 다르거나 없으면 서버에 보내지 않고 실패여야 한다", async () => {
    let called = 0;
    const attempts = createLoginAttempts({
      makeNonce: nonces(),
      makeState: states(),
      exchange: async () => {
        called += 1;
        return "signedIn";
      },
    });
    await attempts.prepare();
    await expect(attempts.finish({ kind: "token", identityToken: "t", state: "state-other" })).resolves.toBe("failed");
    await attempts.prepare();
    await expect(attempts.finish({ kind: "token", identityToken: "t", state: undefined })).resolves.toBe("failed");
    expect(called).toBe(0);
  });

  it("창을 닫으면 알리지 않고, 준비 없이 온 결과는 버려야 한다", async () => {
    const attempts = createLoginAttempts({ makeNonce: nonces(), makeState: states(), exchange: async () => "signedIn" });
    await expect(attempts.finish({ kind: "token", identityToken: "t", state: "state-1" })).resolves.toBe("ignored");
    await attempts.prepare();
    await expect(attempts.finish({ kind: "canceled" })).resolves.toBe("canceled");
    await attempts.prepare();
    await expect(attempts.finish({ kind: "failed" })).resolves.toBe("failed");
  });

  it("서버에 보내는 동안 온 결과는 버려야 한다", async () => {
    let release: (value: "signedIn") => void = () => {};
    const attempts = createLoginAttempts({
      makeNonce: nonces(),
      makeState: states(),
      exchange: () => new Promise((resolve) => (release = resolve)),
    });
    await attempts.prepare();
    const first = attempts.finish({ kind: "token", identityToken: "t1", state: "state-1" });
    await Promise.resolve();
    expect(attempts.isExchanging()).toBe(true);
    await attempts.prepare();
    await expect(attempts.finish({ kind: "token", identityToken: "t2", state: "state-2" })).resolves.toBe("ignored");
    release("signedIn");
    await expect(first).resolves.toBe("signedIn");
    expect(attempts.isExchanging()).toBe(false);
  });
});

describe("로그아웃", () => {
  it("이 브라우저의 쿠키를 서버가 비우게 로그아웃 주소에 보내야 한다", async () => {
    const { send, calls } = fakeFetch(() => json(200, { signed_out: true }));
    await expect(signOut(send)).resolves.toBe(true);
    expect([calls[0]?.url, calls[0]?.init?.method, calls[0]?.init?.credentials]).toEqual([LOGOUT_PATH, "POST", "same-origin"]);
  });

  it("이미 풀린 세션(401)은 로그아웃한 것으로, 닿지 못했거나 거절되면 아닌 것으로 봐야 한다", async () => {
    await expect(signOut(fakeFetch(() => json(401, { error: "unauthorized" })).send)).resolves.toBe(true);
    await expect(signOut(fakeFetch(() => json(403, { error: "origin_mismatch" })).send)).resolves.toBe(false);
    await expect(signOut(fakeFetch(() => Promise.reject(new TypeError("offline"))).send)).resolves.toBe(false);
  });
});

describe("쓰는 중에 풀린 세션", () => {
  it("api가 401을 주면 알리고, 응답은 그대로 돌려줘야 한다", async () => {
    let told = 0;
    const send = watchUnauthorized(fakeFetch(() => json(401, { error: "unauthorized" })).send, () => (told += 1));
    const response = await send("/api/folders");
    expect(response.status).toBe(401);
    expect(told).toBe(1);
  });

  it("다른 상태나, 서명된 주소를 따라가 받은 응답에는 알리지 않아야 한다", async () => {
    let told = 0;
    const redirected = json(401, {});
    Object.defineProperty(redirected, "redirected", { value: true });
    for (const answer of [() => json(200, {}), () => json(403, { error: "origin_mismatch" }), () => redirected]) {
      await watchUnauthorized(fakeFetch(answer).send, () => (told += 1))("/api/photos/p/original");
    }
    expect(told).toBe(0);
  });

  it("풀렸다는 표시는 한 번만 읽혀야 한다", () => {
    const store = new Map<string, string>();
    const storage = {
      getItem: (key: string) => store.get(key) ?? null,
      setItem: (key: string, value: string) => void store.set(key, value),
      removeItem: (key: string) => void store.delete(key),
    };
    expect(takeExpired(storage)).toBe(false);
    rememberExpired(storage);
    expect(takeExpired(storage)).toBe(true);
    expect(takeExpired(storage)).toBe(false);
  });
});
