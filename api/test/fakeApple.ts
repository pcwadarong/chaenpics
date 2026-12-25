import { toBase64url } from "../src/auth/session.ts";

/**
 * 시험 안에서만 만든 가짜 Apple 키와 identity token. 네트워크에 닿지 않고 실제 Apple 값도 쓰지 않는다.
 * 값은 모두 지어낸 것이다.
 */
export const BUNDLE_ID = "com.example.chaenpics-test";
export const SERVICES_ID = "com.example.chaenpics-test.web";
export const OWNER = "000000.fake-owner-sub.0000";
export const NONCE = "test-nonce-0123456789abcdef";

const RS256 = { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" } as const;
const utf8 = (text: string) => new TextEncoder().encode(text);
const json = (value: unknown) => toBase64url(utf8(JSON.stringify(value)));

export type FakeKey = { kid: string; privateKey: CryptoKey; jwk: JsonWebKey & { kid: string } };

export async function fakeKey(kid: string): Promise<FakeKey> {
  const pair = (await crypto.subtle.generateKey(
    { ...RS256, modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]) },
    true,
    ["sign", "verify"],
  )) as CryptoKeyPair;
  const { n, e } = (await crypto.subtle.exportKey("jwk", pair.publicKey)) as JsonWebKey;
  return { kid, privateKey: pair.privateKey, jwk: { kty: "RSA", kid, use: "sig", alg: "RS256", n, e } };
}

export const hashedNonce = async (nonce: string) =>
  Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", utf8(nonce))), (b) => b.toString(16).padStart(2, "0")).join("");

/** 모든 검사를 통과하는 토큰의 값. 시험마다 하나만 바꿔 그 검사가 거절하는지 본다. */
export async function claims(now: number, overrides: Record<string, unknown> = {}) {
  return {
    iss: "https://appleid.apple.com",
    aud: BUNDLE_ID,
    exp: Math.floor(now / 1000) + 600,
    iat: Math.floor(now / 1000),
    sub: OWNER,
    nonce: await hashedNonce(NONCE),
    nonce_supported: true,
    ...overrides,
  };
}

export async function signToken(key: FakeKey, body: Record<string, unknown>, header: Record<string, unknown> = {}) {
  const signed = `${json({ alg: "RS256", kid: key.kid, ...header })}.${json(body)}`;
  return `${signed}.${toBase64url(await crypto.subtle.sign(RS256, key.privateKey, utf8(signed)))}`;
}
