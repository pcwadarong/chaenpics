import { describe, expect, it } from "vitest";
import { APNS_HOSTS } from "../src/apns.ts";
import { probe } from "../staging/apns-probe/index.ts";

type Call = { url: string; init: RequestInit };

/** 받은 요청을 모아 두고 정한 답을 준다. 네트워크에 나가지 않는다. */
function fakeFetch(answer: (call: Call) => Response | Promise<Response>) {
  const calls: Call[] = [];
  const fetch = async (url: string, init: RequestInit) => {
    const call = { url, init };
    calls.push(call);
    return answer(call);
  };
  return { fetch, calls };
}

const reject = (status: number, reason: string) => () => Response.json({ reason }, { status });

describe("APNs에 닿는지 보는 Worker", () => {
  it("두 호스트 모두 MissingProviderToken으로 답하면, 닿은 것으로 봐야 한다", async () => {
    const { fetch, calls } = fakeFetch(reject(403, "MissingProviderToken"));
    const results = await probe(fetch);

    expect(results).toEqual(Object.values(APNS_HOSTS).map((host) => ({ host, ok: true, status: 403, reason: "MissingProviderToken" })));
    expect(calls.every((c) => !new Headers(c.init.headers).has("authorization"))).toBe(true);
  });

  it("APNs가 다른 이유(400 BadDeviceToken)로 답해도, JSON reason이 왔으면 닿은 것으로 봐야 한다", async () => {
    const { fetch } = fakeFetch(reject(400, "BadDeviceToken"));

    expect((await probe(fetch)).map((r) => [r.ok, r.status, r.reason])).toEqual([
      [true, 400, "BadDeviceToken"],
      [true, 400, "BadDeviceToken"],
    ]);
  });

  it("연결이 끊기거나 JSON reason이 없는 답이면, 닿지 않은 것으로 봐야 한다", async () => {
    const { fetch } = fakeFetch(({ url }) =>
      url.startsWith(APNS_HOSTS.sandbox) ? Promise.reject(new TypeError("Network connection lost.")) : new Response("<html>", { status: 400 }),
    );

    expect(await probe(fetch)).toEqual([
      { host: APNS_HOSTS.sandbox, ok: false, status: null, reason: "TypeError: Network connection lost." },
      { host: APNS_HOSTS.production, ok: false, status: 400, reason: "<html>" },
    ]);
  });
});
