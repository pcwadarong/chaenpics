import type { Env } from "./env.ts";
import type { Notification, PushDevice, PushResult, PushSender } from "./jobs/notify.ts";

/** 기기의 `apns_env`마다 보낼 곳. Xcode로 바로 설치한 앱의 토큰은 sandbox에서만 통한다(docs/APPLE.md 6번). */
export const APNS_HOSTS = {
  sandbox: "https://api.sandbox.push.apple.com",
  production: "https://api.push.apple.com",
} as const;

const MINUTE_MS = 60 * 1000;
/**
 * 서명한 토큰을 다시 쓰는 시간. Apple은 20분보다 자주 새로 만들면 429 `TooManyProviderTokenUpdates`로,
 * 60분보다 오래 쓰면 403 `ExpiredProviderToken`으로 거절한다. 둘 사이에서 만료 쪽으로 여유를 둔다.
 */
const TOKEN_REUSE_MS = 50 * MINUTE_MS;
const TOKEN_MIN_AGE_MS = 20 * MINUTE_MS;

export type ApnsConfig = {
  keyId: string;
  teamId: string;
  /** `.p8` 파일 내용 그대로(PEM, PKCS#8). */
  privateKey: string;
  /** 앱 번들 id. */
  topic: string;
};

type Fetch = (input: string, init: RequestInit) => Promise<Response>;

/** APNs가 거절한 이유. 기기 토큰과 서명 토큰은 담지 않는다. */
export class ApnsError extends Error {
  constructor(
    readonly status: number,
    readonly reason: string,
  ) {
    super(`APNs ${status} ${reason}`);
  }
}

const base64Url = (bytes: Uint8Array) =>
  btoa(String.fromCharCode(...bytes))
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/=+$/, "");

const base64UrlJson = (value: unknown) => base64Url(new TextEncoder().encode(JSON.stringify(value)));

function pkcs8FromPem(pem: string): Uint8Array {
  const body = pem.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, "").replace(/\s+/g, "");
  return Uint8Array.from(atob(body), (char) => char.charCodeAt(0));
}

/**
 * APNs 토큰 인증의 서명 토큰(JWT, ES256). WebCrypto의 ECDSA 서명은 r과 s를 이어 붙인 64바이트라 JWS 모양 그대로다.
 * 키를 읽거나 서명하다 실패하면 그 에러를 그대로 던진다. 메시지에 키 내용은 들어 있지 않다.
 */
export async function signProviderToken(key: CryptoKey, { keyId, teamId }: Pick<ApnsConfig, "keyId" | "teamId">, issuedAtMs: number) {
  const unsigned = `${base64UrlJson({ alg: "ES256", kid: keyId })}.${base64UrlJson({ iss: teamId, iat: Math.floor(issuedAtMs / 1000) })}`;
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(unsigned));
  return `${unsigned}.${base64Url(new Uint8Array(signature))}`;
}

/**
 * 애플 푸시로 기기 하나에 알림 하나를 보낸다. 서명 토큰은 이 객체 안에 두고 50분 동안 다시 쓴다.
 * Worker의 isolate가 살아 있는 동안 같은 객체를 쓰도록 `apnsSenderFor`가 잡아 둔다.
 */
export class ApnsSender implements PushSender {
  private key?: Promise<CryptoKey>;
  private token?: { value: string; issuedAt: number };
  private readonly fetch: Fetch;
  private readonly now: () => number;

  constructor(
    private readonly config: ApnsConfig,
    { fetch = (input, init) => globalThis.fetch(input, init), now = () => Date.now() }: { fetch?: Fetch; now?: () => number } = {},
  ) {
    this.fetch = fetch;
    this.now = now;
  }

  /** 지금 쓸 서명 토큰. `iat`는 실제 시계로 정한다. APNs가 자기 시계와 비교한다. */
  async providerToken(): Promise<string> {
    const now = this.now();
    if (this.token && now - this.token.issuedAt < TOKEN_REUSE_MS) return this.token.value;
    this.key ??= crypto.subtle.importKey("pkcs8", pkcs8FromPem(this.config.privateKey), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
    // 키를 읽지 못했으면 다음 호출에서 다시 읽는다. 실패한 Promise를 잡아 두면 secret을 고쳐도 isolate가 바뀔 때까지 계속 실패한다.
    const key = await this.key.catch((error: unknown) => {
      this.key = undefined;
      throw error;
    });
    this.token = { value: await signProviderToken(key, this.config, now), issuedAt: now };
    return this.token.value;
  }

  async send(device: PushDevice, notification: Notification): Promise<PushResult> {
    const host = APNS_HOSTS[device.apns_env as keyof typeof APNS_HOSTS];
    if (!host) throw new Error(`모르는 apns_env: ${device.apns_env}`);
    const token = await this.providerToken();
    let response: Response;
    try {
      response = await this.fetch(`${host}/3/device/${device.apns_token}`, {
        method: "POST",
        headers: {
          authorization: `bearer ${token}`,
          "apns-topic": this.config.topic,
          "apns-push-type": "alert",
          "apns-priority": "10",
          // 폰에 같은 종류의 알림이 남아 있으면 새것으로 바꾼다. 일주일에 한 번이라 쌓일 일은 적지만, 두 번 보낸 실행이 있어도 하나만 보인다.
          "apns-collapse-id": notification.kind,
          "content-type": "application/json",
        },
        body: JSON.stringify({ aps: { alert: { title: notification.title, body: notification.body }, sound: "default" }, kind: notification.kind }),
      });
    } catch (error) {
      // fetch의 에러 메시지에 주소(기기 토큰이 든 경로)가 섞일 수 있어서 이름만 남긴다.
      throw new Error(`APNs에 닿지 못했어요(${new URL(host).hostname}, ${error instanceof Error ? error.name : "unknown"})`);
    }
    if (response.status === 200) return "sent";
    const reason = await response
      .json<{ reason?: string }>()
      .then((body) => body.reason ?? "")
      .catch(() => "");
    // 앱을 지웠거나 토큰이 바뀌어 더는 받을 수 없는 기기다. 410만 본다.
    // 400 BadDeviceToken은 토큰이 틀린 것과 환경(sandbox, production)이 엇갈린 것을 가르지 못한다. 엇갈림으로 줄을 지우면
    // 앱은 같은 값이면 다시 등록하지 않아 백업 알림이 조용히 끊기므로, 기기를 두고 실패로 남겨 다음 실행에서 다시 보낸다.
    if (response.status === 410) return "unregistered";
    // 서명 토큰이 오래됐다는 답이면 다음 보내기에서 새로 만든다. 방금 만든 것이면(20분 안) 그대로 둬서 429를 부르지 않는다.
    if (response.status === 403 && reason === "ExpiredProviderToken" && this.token && this.now() - this.token.issuedAt >= TOKEN_MIN_AGE_MS) {
      this.token = undefined;
    }
    throw new ApnsError(response.status, reason || "unknown");
  }
}

let cached: { signature: string; sender: ApnsSender } | undefined;

/**
 * 푸시 키가 들어 있으면 보낼 곳을, 하나라도 비었으면 undefined를 준다. 없으면 알림은 판정만 하고 남기지 않는다(notify.ts).
 * 같은 isolate에서 다음 예약 실행이 오면 서명 토큰을 다시 쓰려고 같은 객체를 준다. 값이 바뀌면 새로 만든다.
 */
export function apnsSenderFor(env: Pick<Env, "APNS_KEY_ID" | "APPLE_TEAM_ID" | "APNS_PRIVATE_KEY" | "APPLE_BUNDLE_ID">): ApnsSender | undefined {
  const { APNS_KEY_ID: keyId, APPLE_TEAM_ID: teamId, APNS_PRIVATE_KEY: privateKey, APPLE_BUNDLE_ID: topic } = env;
  if (!keyId || !teamId || !privateKey || !topic) return undefined;
  const signature = [keyId, teamId, privateKey, topic].join("\n");
  if (cached?.signature !== signature) cached = { signature, sender: new ApnsSender({ keyId, teamId, privateKey, topic }) };
  return cached.sender;
}
