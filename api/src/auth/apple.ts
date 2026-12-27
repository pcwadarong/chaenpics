import type { AuthEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { type Client, decodeJsonPart, fromBase64url, sha256 } from "./session.ts";

export const APPLE_ISSUER = "https://appleid.apple.com";
const APPLE_KEYS_URL = "https://appleid.apple.com/auth/keys";

/**
 * 키 목록을 받으려고 한 뒤 이 시간 안에는 또 받지 않는다. 성공과 상관없이 시도한 때부터 센다.
 * 지어낸 `kid`나 Apple이 느리거나 실패할 때 요청마다 Apple에 다시 묻지 않게 한다.
 * 그 대신 Apple이 키를 바꾼 직후 누가 지어낸 `kid`로 먼저 다시 받게 하면, 새 `kid`로 온 진짜 로그인은 최대 이 시간 동안 거절된다.
 */
export const KEYS_REFETCH_INTERVAL_MS = 60_000;

const RS256 = { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" } as const;

/**
 * Apple의 공개 키 목록. Worker가 살아 있는 동안 캐시하고, 모르는 `kid`가 오면 한 번만 다시 받는다.
 * Apple이 키를 바꾸면 새 `kid`로 서명한 토큰이 오므로 기한을 두지 않아도 새 키를 받는다.
 * 받는 중에 온 요청은 같은 받기를 기다린다. 동시에 여러 번 와도 Apple에는 한 번만 묻는다.
 */
export class AppleKeys {
  #keys = new Map<string, CryptoKey>();
  #attemptedAt = Number.NEGATIVE_INFINITY;
  #loading: Promise<Map<string, CryptoKey>> | null = null;

  constructor(
    private readonly load: () => Promise<unknown> = loadAppleKeys,
    private readonly clock: () => number = Date.now,
  ) {}

  async get(kid: string): Promise<CryptoKey | undefined> {
    const known = this.#keys.get(kid);
    if (known) return known;
    if (!this.#loading) {
      if (this.clock() - this.#attemptedAt < KEYS_REFETCH_INTERVAL_MS) return undefined;
      this.#attemptedAt = this.clock();
      this.#loading = this.load()
        .then(importKeys)
        .then((keys) => (this.#keys = keys))
        .finally(() => (this.#loading = null));
    }
    return (await this.#loading).get(kid);
  }
}

async function loadAppleKeys(): Promise<unknown> {
  const response = await fetch(APPLE_KEYS_URL).catch(() => null);
  if (!response?.ok) throw new ApiError(502, "apple_keys_unavailable");
  return response.json().catch(() => null);
}

async function importKeys(body: unknown): Promise<Map<string, CryptoKey>> {
  const list = (body as { keys?: unknown } | null)?.keys;
  if (!Array.isArray(list)) throw new ApiError(502, "apple_keys_unavailable");
  const keys = new Map<string, CryptoKey>();
  for (const jwk of list as JsonWebKey[]) {
    const kid = (jwk as { kid?: unknown }).kid;
    if (typeof kid !== "string" || jwk.kty !== "RSA" || jwk.alg !== "RS256") continue;
    keys.set(kid, await crypto.subtle.importKey("jwk", { kty: "RSA", n: jwk.n, e: jwk.e, alg: "RS256", ext: true }, RS256, false, ["verify"]));
  }
  return keys;
}

/** 어느 검사에서 걸렸는지. 응답에는 싣지 않고(모두 `login_rejected`) Worker 로그에 이 값만 남긴다(`logRejection`). */
export type Rejection = "malformed" | "signature" | "issuer" | "audience" | "expired" | "nonce" | "subject";

export type Verdict = { client: Client } | { rejected: Rejection };

/**
 * 거절한 이유를 Worker 로그에 코드값 하나로 남긴다. 응답은 모두 같은 `login_rejected`라서 `wrangler tail`이나 대시보드의 Workers Logs로만 가를 수 있다(docs/APPLE.md 8번).
 * 토큰 원문, sub, email은 받지도 않는다.
 */
export function logRejection(reason: Rejection) {
  console.log(`로그인 거절: ${reason}`);
}

const hex = (bytes: Uint8Array) => Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");

/**
 * Sign in with Apple의 identity token을 검사한다(docs/APPLE.md "조각 1의 규칙").
 * `nonce`는 앱과 웹이 로그인마다 만든 원래 값이다. 둘 다 그 SHA-256(16진수 소문자)을 Apple에 넘기므로 해시해서 비교한다.
 * 토큰 안의 값은 해시라서, 토큰만 빼 간 사람은 원래 값을 몰라 이 검사를 넘지 못한다.
 */
export async function verifyIdentityToken(
  token: string,
  { nonce, env, keys, now }: { nonce: string; env: AuthEnv; keys: AppleKeys; now: number },
): Promise<Verdict> {
  const parts = token.split(".");
  if (parts.length !== 3) return { rejected: "malformed" };
  const [headerPart, claimsPart, signaturePart] = parts as [string, string, string];
  const header = decodeJsonPart(headerPart);
  const claims = decodeJsonPart(claimsPart);
  const signature = fromBase64url(signaturePart);
  if (!header || !claims || !signature || header.alg !== "RS256" || typeof header.kid !== "string") return { rejected: "malformed" };

  const key = await keys.get(header.kid);
  const signed = new TextEncoder().encode(`${headerPart}.${claimsPart}`);
  if (!key || !(await crypto.subtle.verify(RS256, key, signature, signed))) return { rejected: "signature" };

  if (claims.iss !== APPLE_ISSUER) return { rejected: "issuer" };
  const client = audienceClient(claims.aud, env);
  if (!client) return { rejected: "audience" };
  if (typeof claims.exp !== "number" || claims.exp * 1000 <= now) return { rejected: "expired" };
  if (typeof claims.nonce !== "string" || claims.nonce !== hex(await sha256(nonce))) return { rejected: "nonce" };

  const sub = claims.sub;
  if (typeof sub !== "string" || sub === "") return { rejected: "subject" };
  if (!env.OWNER_APPLE_SUB) {
    // 소유자가 자기 sub를 처음 아는 유일한 길이다(docs/APPLE.md 8번). 위 검사를 모두 넘은 토큰만 남겨서 지어낸 sub는 찍히지 않는다.
    // 토큰 원문과 email은 남기지 않는다. staging과 prod는 이 줄이 Workers Logs에 7일 남는다(wrangler.jsonc의 observability).
    console.log(`허용할 Apple 계정이 아직 없어 거절한 로그인의 sub: ${sub}`);
    return { rejected: "subject" };
  }
  return sub === env.OWNER_APPLE_SUB ? { client } : { rejected: "subject" };
}

/** 번들 id면 앱, Services ID면 웹. 둘 밖이거나 설정이 비었으면 거절한다. */
function audienceClient(aud: unknown, env: AuthEnv): Client | null {
  if (typeof aud !== "string" || aud === "") return null;
  if (aud === env.APPLE_BUNDLE_ID) return "app";
  if (aud === env.APPLE_SERVICES_ID) return "web";
  return null;
}
