import { APNS_HOSTS } from "../../src/apns.ts";

/**
 * APNs는 HTTP/2만 받는다. Worker의 fetch가 HTTP/2로 나가는지 Cloudflare 문서에 적혀 있지 않아서, 실제로 한 번 물어본다.
 *
 * 서명 토큰 없이 어디에도 없는 기기 토큰(0 64개)으로 보낸다. 알림은 어느 폰에도 가지 않는다.
 * APNs가 요청을 읽었다면 403 `MissingProviderToken`을 JSON으로 답한다. HTTP/2로 닿지 못하면 연결이 끊기거나 다른 답이 온다.
 */
const NOWHERE = "0".repeat(64);
const TOPIC = "com.pcwadarong.chaenpics";

type Fetch = (input: string, init: RequestInit) => Promise<Response>;

export type ProbeResult = { host: string; ok: boolean; status: number | null; reason: string };

export async function probe(fetch: Fetch): Promise<ProbeResult[]> {
  return Promise.all(
    Object.values(APNS_HOSTS).map(async (host): Promise<ProbeResult> => {
      try {
        const response = await fetch(`${host}/3/device/${NOWHERE}`, {
          method: "POST",
          headers: { "apns-topic": TOPIC, "apns-push-type": "alert", "content-type": "application/json" },
          body: JSON.stringify({ aps: { alert: "probe" } }),
        });
        const text = await response.text();
        let reason = text.slice(0, 200);
        try {
          reason = (JSON.parse(text) as { reason?: string }).reason ?? reason;
        } catch {}
        return { host, ok: response.status === 403 && reason === "MissingProviderToken", status: response.status, reason };
      } catch (error) {
        return { host, ok: false, status: null, reason: error instanceof Error ? `${error.name}: ${error.message}` : "unknown" };
      }
    }),
  );
}

export default {
  async fetch(): Promise<Response> {
    const results = await probe((input, init) => fetch(input, init));
    return Response.json({ http2_reached_apns: results.every((r) => r.ok), results });
  },
};
