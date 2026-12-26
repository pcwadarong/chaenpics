import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { AppleKeys, KEYS_REFETCH_INTERVAL_MS, logRejection, verifyIdentityToken } from "../src/auth/apple.ts";
import type { AuthEnv } from "../src/env.ts";
import { BUNDLE_ID, claims, type FakeKey, fakeKey, NONCE, OWNER, SERVICES_ID, signToken } from "./fakeApple.ts";

const NOW = Date.parse("2026-12-26T00:00:00Z");

const env: AuthEnv = { APPLE_BUNDLE_ID: BUNDLE_ID, APPLE_SERVICES_ID: SERVICES_ID, WEB_ORIGIN: "", OWNER_APPLE_SUB: OWNER };

let apple: FakeKey;
let stranger: FakeKey;
beforeAll(async () => {
  [apple, stranger] = await Promise.all([fakeKey("apple-kid-1"), fakeKey("apple-kid-1")]);
});
afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

/** Apple 키 목록 대신 쓰는 가짜. 몇 번 받았는지 센다. */
function fakeJwks(...keys: FakeKey[]) {
  const load = vi.fn(async () => ({ keys: keys.map((key) => key.jwk) }));
  return { load, keys: new AppleKeys(load, () => NOW) };
}

const verify = (token: string, options: { nonce?: string; env?: AuthEnv; keys?: AppleKeys } = {}) =>
  verifyIdentityToken(token, { nonce: options.nonce ?? NONCE, env: options.env ?? env, keys: options.keys ?? fakeJwks(apple).keys, now: NOW });

describe("identity token 검증", () => {
  it("모든 검사를 넘으면 aud가 번들 id일 때 앱, Services ID일 때 웹이어야 한다", async () => {
    expect(await verify(await signToken(apple, await claims(NOW)))).toEqual({ client: "app" });
    expect(await verify(await signToken(apple, await claims(NOW, { aud: SERVICES_ID })))).toEqual({ client: "web" });
  });

  it.each([
    ["다른 키로 서명했으면", "signature", async () => signToken(stranger, await claims(NOW))],
    ["모르는 kid면", "signature", async () => signToken(apple, await claims(NOW), { kid: "unknown-kid" })],
    ["alg가 RS256이 아니면", "malformed", async () => signToken(apple, await claims(NOW), { alg: "none" })],
    ["iss가 Apple이 아니면", "issuer", async () => signToken(apple, await claims(NOW, { iss: "https://appleid.example.com" }))],
    ["aud가 두 값 밖이면", "audience", async () => signToken(apple, await claims(NOW, { aud: "com.example.other" }))],
    ["aud가 배열이면", "audience", async () => signToken(apple, await claims(NOW, { aud: [BUNDLE_ID] }))],
    ["exp가 지금이면", "expired", async () => signToken(apple, await claims(NOW, { exp: NOW / 1000 }))],
    ["exp가 지났으면", "expired", async () => signToken(apple, await claims(NOW, { exp: NOW / 1000 - 1 }))],
    ["nonce가 없으면", "nonce", async () => signToken(apple, await claims(NOW, { nonce: undefined }))],
    ["nonce를 해시하지 않고 넣었으면", "nonce", async () => signToken(apple, await claims(NOW, { nonce: NONCE }))],
    ["sub가 소유자가 아니면", "subject", async () => signToken(apple, await claims(NOW, { sub: "000000.someone-else.0000" }))],
  ])("%s 거절해야 한다", async (_, reason, make) => {
    expect(await verify(await make())).toEqual({ rejected: reason });
  });

  it("서명 뒤에 값을 바꾼 토큰은 거절해야 한다", async () => {
    const [header, , signature] = (await signToken(apple, await claims(NOW))).split(".");
    const forged = Buffer.from(JSON.stringify(await claims(NOW, { sub: "000000.someone-else.0000" }))).toString("base64url");
    expect(await verify(`${header}.${forged}.${signature}`)).toEqual({ rejected: "signature" });
  });

  it("요청의 nonce가 토큰을 만들 때와 다르면 거절해야 한다", async () => {
    expect(await verify(await signToken(apple, await claims(NOW)), { nonce: "another-nonce-0123456789" })).toEqual({ rejected: "nonce" });
  });

  it("Services ID가 비어 있으면 aud가 빈 토큰도 웹으로 받지 않아야 한다", async () => {
    const noWeb = { ...env, APPLE_SERVICES_ID: "" };
    expect(await verify(await signToken(apple, await claims(NOW, { aud: "" })), { env: noWeb })).toEqual({ rejected: "audience" });
  });

  it("설정에 APPLE_BUNDLE_ID가 없으면 앱의 토큰을 audience로 거절해야 한다", async () => {
    // 배포한 wrangler 설정이 이 값을 넣기 전에 만든 것이면 Worker의 env에 이 칸이 아예 없다.
    const noBundle = { ...env, APPLE_BUNDLE_ID: undefined } as unknown as AuthEnv;
    expect(await verify(await signToken(apple, await claims(NOW)), { env: noBundle })).toEqual({ rejected: "audience" });
  });

  it.each([["JWT가 아니면", "not-a-token"], ["조각이 base64url이 아니면", "a.b.c"], ["조각이 넷이면", "a.b.c.d"]])("%s 거절해야 한다", async (_, token) => {
    expect(await verify(token)).toEqual({ rejected: "malformed" });
  });
});

describe("OWNER_APPLE_SUB가 비어 있을 때", () => {
  const noOwner = { ...env, OWNER_APPLE_SUB: "" };

  it("모든 로그인을 거절하고, 검사를 모두 넘은 토큰의 sub만 한 줄 남겨야 한다", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    const token = await signToken(apple, await claims(NOW));
    expect(await verify(token, { env: noOwner })).toEqual({ rejected: "subject" });
    expect(await verify(token, { env: { ...env, OWNER_APPLE_SUB: undefined } })).toEqual({ rejected: "subject" });
    expect(log.mock.calls).toEqual([[expect.stringContaining(OWNER)], [expect.stringContaining(OWNER)]]);
    // 토큰 원문은 남기지 않는다.
    expect(log.mock.calls.flat().join("\n")).not.toContain(token.split(".")[1]);
  });

  it.each([
    ["서명", async () => signToken(stranger, await claims(NOW))],
    ["iss", async () => signToken(apple, await claims(NOW, { iss: "https://appleid.example.com" }))],
    ["aud", async () => signToken(apple, await claims(NOW, { aud: "com.example.other" }))],
    ["exp", async () => signToken(apple, await claims(NOW, { exp: NOW / 1000 - 1 }))],
    ["nonce", async () => signToken(apple, await claims(NOW, { nonce: "0".repeat(64) }))],
  ])("%s 검사에서 걸린 토큰의 sub는 남기지 않아야 한다", async (_, make) => {
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    expect(await verify(await make(), { env: noOwner })).not.toHaveProperty("client");
    expect(log).not.toHaveBeenCalled();
  });

  it("OWNER_APPLE_SUB를 넣은 뒤에는 다른 계정이 거절돼도 sub를 남기지 않아야 한다", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    expect(await verify(await signToken(apple, await claims(NOW, { sub: "000000.someone-else.0000" })))).toEqual({ rejected: "subject" });
    expect(log).not.toHaveBeenCalled();
  });
});

describe("거절 이유 로그", () => {
  it("이유의 코드값만 한 줄 남겨야 한다", () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    logRejection("audience");
    expect(log.mock.calls).toEqual([["로그인 거절: audience"]]);
  });
});

describe("Apple 키 목록 캐시", () => {
  it("한 번 받은 키는 다시 받지 않아야 한다", async () => {
    const { load, keys } = fakeJwks(apple);
    const token = await signToken(apple, await claims(NOW));
    await verify(token, { keys });
    await verify(token, { keys });
    expect(load).toHaveBeenCalledTimes(1);
  });

  it("모르는 kid가 오면 한 번만 다시 받고, 잠시 동안은 또 받지 않아야 한다", async () => {
    let now = NOW;
    let served = [apple.jwk];
    const load = vi.fn(async () => ({ keys: served }));
    const keys = new AppleKeys(load, () => now);
    const rotated = await fakeKey("apple-kid-2");
    const token = await signToken(rotated, await claims(NOW));

    expect(await verify(token, { keys })).toEqual({ rejected: "signature" });
    expect(await verify(token, { keys })).toEqual({ rejected: "signature" });
    expect(load).toHaveBeenCalledTimes(1);

    // Apple이 키를 바꾼 뒤. 잠시가 지나면 다시 받아 새 키로 통과한다.
    served = [apple.jwk, rotated.jwk];
    now += KEYS_REFETCH_INTERVAL_MS;
    expect(await verify(token, { keys })).toEqual({ client: "app" });
    expect(load).toHaveBeenCalledTimes(2);
  });

  it("키 목록을 받지 못하면 502로 알리고, 잠시 동안은 다시 받지 않다가 지나면 다시 받아야 한다", async () => {
    const fetch = vi
      .fn()
      .mockResolvedValueOnce(new Response("down", { status: 503 }))
      .mockResolvedValue(Response.json({ keys: [apple.jwk] }));
    vi.stubGlobal("fetch", fetch);
    let now = NOW;
    const keys = new AppleKeys(undefined, () => now);
    const token = await signToken(apple, await claims(NOW));
    await expect(verify(token, { keys })).rejects.toMatchObject({ status: 502, code: "apple_keys_unavailable" });

    // 실패한 뒤에도 시도한 때부터 세어, 모르는 kid마다 Apple에 다시 묻지 않는다.
    expect(await verify(token, { keys })).toEqual({ rejected: "signature" });
    expect(await verify(await signToken(apple, await claims(NOW), { kid: "made-up-kid" }), { keys })).toEqual({ rejected: "signature" });
    expect(fetch).toHaveBeenCalledTimes(1);

    now += KEYS_REFETCH_INTERVAL_MS;
    expect(await verify(token, { keys })).toEqual({ client: "app" });
    expect(fetch.mock.calls.map(([url]) => String(url))).toEqual(["https://appleid.apple.com/auth/keys", "https://appleid.apple.com/auth/keys"]);
  });

  it("지어낸 kid로 동시에 20번 와도 키 목록은 한 번만 받아야 한다", async () => {
    let release!: () => void;
    const gate = new Promise<void>((resolve) => (release = resolve));
    const load = vi.fn(async () => {
      await gate;
      return { keys: [apple.jwk] };
    });
    const keys = new AppleKeys(load, () => NOW);
    const forged = await Promise.all(Array.from({ length: 20 }, async (_, i) => signToken(apple, await claims(NOW), { kid: `made-up-${i}` })));
    const verdicts = Promise.all(forged.map((token) => verify(token, { keys })));
    release();
    expect(new Set((await verdicts).map((v) => JSON.stringify(v)))).toEqual(new Set([JSON.stringify({ rejected: "signature" })]));
    expect(load).toHaveBeenCalledTimes(1);
  });

  it("받는 중에 온 진짜 로그인은 같은 받기를 기다려 통과해야 한다", async () => {
    let release!: () => void;
    const gate = new Promise<void>((resolve) => (release = resolve));
    const load = vi.fn(async () => {
      await gate;
      return { keys: [apple.jwk] };
    });
    const keys = new AppleKeys(load, () => NOW);
    const forged = verify(await signToken(apple, await claims(NOW), { kid: "made-up" }), { keys });
    const real = verify(await signToken(apple, await claims(NOW)), { keys });
    release();
    expect([await forged, await real]).toEqual([{ rejected: "signature" }, { client: "app" }]);
    expect(load).toHaveBeenCalledTimes(1);
  });

  it("동시에 기다리던 요청은 받기가 실패하면 모두 502여야 한다", async () => {
    const load = vi.fn(async () => {
      throw Object.assign(new Error("down"), { status: 502, code: "apple_keys_unavailable" });
    });
    const keys = new AppleKeys(load, () => NOW);
    const token = await signToken(apple, await claims(NOW));
    const results = await Promise.allSettled([verify(token, { keys }), verify(token, { keys })]);
    expect(results.map((r) => r.status)).toEqual(["rejected", "rejected"]);
    expect(load).toHaveBeenCalledTimes(1);
  });

  it("RS256 RSA 키가 아닌 항목은 건너뛰어야 한다", async () => {
    const load = async () => ({ keys: [{ kty: "EC", kid: "ec", alg: "ES256" }, apple.jwk] });
    expect(await verify(await signToken(apple, await claims(NOW)), { keys: new AppleKeys(load, () => NOW) })).toEqual({ client: "app" });
  });
});
