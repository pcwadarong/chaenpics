import { describe, expect, it } from "vitest";
import { ApnsError, ApnsSender, apnsSenderFor } from "../src/apns.ts";
import type { Notification, PushDevice } from "../src/jobs/notify.ts";

const MINUTE = 60 * 1000;
const START = Date.parse("2026-12-26T00:00:00Z");

/** 시험마다 새로 만드는 가짜 키. 레포에도 Apple에도 없는 키다. */
async function fakeKey() {
  const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const pkcs8 = new Uint8Array((await crypto.subtle.exportKey("pkcs8", pair.privateKey)) as ArrayBuffer);
  const body = btoa(String.fromCharCode(...pkcs8)).replace(/(.{64})/g, "$1\n");
  return { pem: `-----BEGIN PRIVATE KEY-----\n${body}\n-----END PRIVATE KEY-----\n`, publicKey: pair.publicKey };
}

const fromBase64Url = (text: string) => Uint8Array.from(atob(text.replaceAll("-", "+").replaceAll("_", "/")), (c) => c.charCodeAt(0));
const decodePart = (part: string) => JSON.parse(new TextDecoder().decode(fromBase64Url(part)));

type Call = { url: string; init: RequestInit };

/** 받은 요청을 모아 두고 정한 답을 준다. 네트워크에 나가지 않는다. */
function fakeFetch(answer: (call: Call) => Response | Promise<Response> = () => new Response(null, { status: 200 })) {
  const calls: Call[] = [];
  const fetch = async (url: string, init: RequestInit) => {
    const call = { url, init };
    calls.push(call);
    return answer(call);
  };
  return { fetch, calls };
}

const reject = (status: number, reason: string) => () => Response.json({ reason }, { status });

const TOKEN = "ab".repeat(32);
const device = (apns_env = "sandbox"): PushDevice => ({ id: "11111111-1111-4111-8111-111111111111", apns_token: TOKEN, apns_env });
const backup: Notification = { kind: "backup_due", title: "백업할 때예요", body: "아직 백업한 기록이 없어요", photo_count: null };

async function setup(answer?: (call: Call) => Response | Promise<Response>) {
  const key = await fakeKey();
  let now = START;
  const fake = fakeFetch(answer);
  const sender = new ApnsSender({ keyId: "KEYID12345", teamId: "TEAMID1234", privateKey: key.pem, topic: "com.pcwadarong.chaenpics" }, { fetch: fake.fetch, now: () => now });
  return { sender, key, calls: fake.calls, advance: (ms: number) => void (now += ms), authorization: (i: number) => new Headers(fake.calls[i]!.init.headers).get("authorization")! };
}

describe("서명 토큰", () => {
  it("ES256으로 서명하고, 머리에 Key ID, 본문에 팀 id와 실제 시계의 초를 담아야 한다", async () => {
    const { sender, key } = await setup();
    const [header, claims, signature] = (await sender.providerToken()).split(".");

    expect(decodePart(header!)).toEqual({ alg: "ES256", kid: "KEYID12345" });
    expect(decodePart(claims!)).toEqual({ iss: "TEAMID1234", iat: START / 1000 });
    const signed = new TextEncoder().encode(`${header}.${claims}`);
    expect(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key.publicKey, fromBase64Url(signature!), signed)).toBe(true);
  });

  it("50분 안에는 같은 토큰을 다시 쓰고, 50분이 되면 새로 만들어야 한다", async () => {
    const { sender, advance, authorization } = await setup();
    await sender.send(device(), backup);
    advance(50 * MINUTE - 1);
    await sender.send(device(), backup);
    expect(authorization(1)).toBe(authorization(0));

    advance(1);
    await sender.send(device(), backup);
    expect(authorization(2)).not.toBe(authorization(0));
    expect(decodePart(authorization(2).split(".")[1]!).iat).toBe((START + 50 * MINUTE) / 1000);
  });

  it("오래된 토큰이라는 답이 오면 다음에 새로 만들고, 만든 지 20분이 안 됐으면 그대로 써야 한다", async () => {
    const { sender, advance, authorization } = await setup(reject(403, "ExpiredProviderToken"));
    await expect(sender.send(device(), backup)).rejects.toThrow("APNs 403 ExpiredProviderToken");
    advance(20 * MINUTE - 1);
    await expect(sender.send(device(), backup)).rejects.toThrow(ApnsError);
    advance(1);
    await expect(sender.send(device(), backup)).rejects.toThrow(ApnsError);
    expect(authorization(1)).toBe(authorization(0));
    expect(authorization(2)).toBe(authorization(0));

    await expect(sender.send(device(), backup)).rejects.toThrow(ApnsError);
    expect(authorization(3)).not.toBe(authorization(0));
  });

  it("키를 읽지 못하면 던지고, 키 내용은 에러에 담지 않아야 한다", async () => {
    const sender = new ApnsSender({ keyId: "K", teamId: "T", privateKey: "-----BEGIN PRIVATE KEY-----\nbm90LWEta2V5\n-----END PRIVATE KEY-----", topic: "t" }, { fetch: fakeFetch().fetch });

    const error = await sender.send(device(), backup).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(Error);
    expect(String(error)).not.toContain("bm90LWEta2V5");
  });
});

describe("보내기", () => {
  it("기기의 apns_env에 맞는 호스트로, 토큰은 경로에만 넣어 보내야 한다", async () => {
    const { sender, calls } = await setup();
    expect(await sender.send(device("sandbox"), backup)).toBe("sent");
    expect(await sender.send(device("production"), backup)).toBe("sent");

    expect(calls.map((c) => c.url)).toEqual([`https://api.sandbox.push.apple.com/3/device/${TOKEN}`, `https://api.push.apple.com/3/device/${TOKEN}`]);
    const headers = new Headers(calls[0]!.init.headers);
    expect(calls[0]!.init.method).toBe("POST");
    expect(headers.get("apns-topic")).toBe("com.pcwadarong.chaenpics");
    expect(headers.get("apns-push-type")).toBe("alert");
    expect(headers.get("apns-collapse-id")).toBe("backup_due");
    expect(JSON.parse(calls[0]!.init.body as string)).toEqual({
      aps: { alert: { title: "백업할 때예요", body: "아직 백업한 기록이 없어요" }, sound: "default" },
      kind: "backup_due",
    });
  });

  it("모르는 apns_env면 보내지 않고 던져야 한다", async () => {
    const { sender, calls } = await setup();
    await expect(sender.send(device("staging"), backup)).rejects.toThrow("모르는 apns_env: staging");
    expect(calls).toEqual([]);
  });

  it.each([
    [410, "Unregistered"],
    [410, "ExpiredToken"],
  ])("%i %s이면, 더는 받을 수 없는 기기로 알려야 한다", async (status, reason) => {
    const { sender } = await setup(reject(status, reason));
    expect(await sender.send(device(), backup)).toBe("unregistered");
  });

  it.each([
    // 토큰이 틀린 것과 환경이 엇갈린 것을 가르지 못해서 기기를 지우지 않는다.
    [400, "BadDeviceToken"],
    [400, "DeviceTokenNotForTopic"],
    [400, "BadTopic"],
    [403, "InvalidProviderToken"],
    [429, "TooManyRequests"],
    [500, "InternalServerError"],
    [503, "ServiceUnavailable"],
  ])("%i %s이면, 기기는 두고 그 이유를 담아 던져야 한다", async (status, reason) => {
    const { sender } = await setup(reject(status, reason));
    const error = await sender.send(device(), backup).catch((e: unknown) => e);

    expect(error).toBeInstanceOf(ApnsError);
    expect((error as ApnsError).message).toBe(`APNs ${status} ${reason}`);
  });

  it("본문이 JSON이 아닌 실패도, 던져야 한다", async () => {
    const { sender } = await setup(() => new Response("bad gateway", { status: 502 }));
    await expect(sender.send(device(), backup)).rejects.toThrow("APNs 502 unknown");
  });

  it("연결이 끊기면, 기기 토큰이 든 주소를 빼고 던져야 한다", async () => {
    const { sender } = await setup(({ url }) => Promise.reject(new TypeError(`fetch failed: ${url}`)));
    const error = (await sender.send(device(), backup).catch((e: unknown) => e)) as Error;

    expect(error.message).toBe("APNs에 닿지 못했어요(api.sandbox.push.apple.com, TypeError)");
    expect(error.message).not.toContain(TOKEN);
  });
});

describe("푸시 키 설정", () => {
  const env = { APNS_KEY_ID: "KEYID12345", APPLE_TEAM_ID: "TEAMID1234", APNS_PRIVATE_KEY: "pem", APPLE_BUNDLE_ID: "com.pcwadarong.chaenpics" };

  it.each(["APNS_KEY_ID", "APPLE_TEAM_ID", "APNS_PRIVATE_KEY", "APPLE_BUNDLE_ID"])("%s가 비어 있으면, 보낼 곳이 없어야 한다", (name) => {
    expect(apnsSenderFor({ ...env, [name]: "" })).toBeUndefined();
  });

  it("값이 같으면 같은 객체를 줘서 서명 토큰을 다시 쓰고, 바뀌면 새로 만들어야 한다", () => {
    const first = apnsSenderFor(env);
    expect(first).toBeInstanceOf(ApnsSender);
    expect(apnsSenderFor({ ...env })).toBe(first);
    expect(apnsSenderFor({ ...env, APNS_KEY_ID: "OTHERKEY12" })).not.toBe(first);
  });
});
