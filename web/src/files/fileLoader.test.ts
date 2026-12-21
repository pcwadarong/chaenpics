import { describe, expect, it } from "vitest";
import { createFileLoader, FileLoadError } from "./fileLoader.ts";

const SIGNED = "http://localhost:5173/cdn-cgi/local/r2/s3/bucket/thumbs/sm/x.jpg?X-Amz-Signature=secret";

type Reply = { status: number; type?: string; body?: string };

/**
 * 서버 주소로 부르면 차례로 정한 응답을 준다. 진짜 fetch처럼 서명된 주소를 따라간 결과라 응답의 url은 서명된 주소다.
 * 화면이 받는 값과 오류에 이 주소가 새지 않는지 본다.
 */
function fakeFetch(replies: Reply[]) {
  const requests: { url: string; headers: Record<string, string> }[] = [];
  const fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
    requests.push({ url: String(input), headers: { ...(init?.headers as Record<string, string>) } });
    const reply = replies.shift();
    if (reply === undefined) throw new Error("정해 두지 않은 요청");
    const response = new Response(reply.body ?? "bytes", {
      status: reply.status,
      headers: { "content-type": reply.type ?? "application/octet-stream" },
    });
    Object.defineProperty(response, "url", { value: SIGNED });
    return response;
  };
  return { fetch: fetch as typeof globalThis.fetch, requests };
}

function loader(replies: Reply[], options: { capacity?: number; concurrency?: number } = {}) {
  const server = fakeFetch(replies);
  const revoked: string[] = [];
  let made = 0;
  const files = createFileLoader({
    fetch: server.fetch,
    headers: () => ({ authorization: "Bearer test" }),
    createObjectURL: () => `blob:test/${++made}`,
    revokeObjectURL: (url) => revoked.push(url),
    ...options,
  });
  return { files, requests: server.requests, revoked };
}

const expired: Reply = { status: 403, type: "application/xml", body: "<Error><Code>ExpiredRequest</Code></Error>" };

describe("파일 받기", () => {
  it("서버 주소에 로그인 헤더를 붙여 부르고 blob 주소만 돌려줘야 한다", async () => {
    const { files, requests } = loader([{ status: 200 }]);

    const url = await files.load("photo-40", "thumb_sm");

    expect(url).toBe("blob:test/1");
    expect(requests).toEqual([{ url: "/api/photos/photo-40/thumb_sm", headers: { authorization: "Bearer test" } }]);
  });

  it("서명된 주소가 만료돼 403을 받으면 서명된 주소가 아니라 서버 주소부터 다시 불러야 한다", async () => {
    const { files, requests } = loader([expired, { status: 200 }]);

    await expect(files.load("photo-40", "thumb_lg")).resolves.toBe("blob:test/1");
    expect(requests.map((request) => request.url)).toEqual(["/api/photos/photo-40/thumb_lg", "/api/photos/photo-40/thumb_lg"]);
  });

  it("다시 불러도 403이면 더 붙잡지 않고 만료로 알려야 하고, 오류에 서명된 주소가 없어야 한다", async () => {
    const { files, requests } = loader([expired, expired]);

    const error = await files.load("photo-40", "thumb_sm").catch((caught: unknown) => caught);

    expect(error).toBeInstanceOf(FileLoadError);
    expect((error as FileLoadError).problem).toBe("expired");
    expect(String(error)).not.toContain("X-Amz");
    expect(String(error)).not.toContain(SIGNED);
    expect(requests).toHaveLength(2);
  });

  it("서버의 404와 R2의 404를 나눠 알려야 한다", async () => {
    const server = loader([
      { status: 404, type: "application/json", body: '{"error":"photo_not_found"}' },
      { status: 404, type: "application/xml", body: "<Error><Code>NoSuchKey</Code></Error>" },
    ]);

    await expect(server.files.load("gone", "thumb_sm")).rejects.toMatchObject({ problem: "photo_not_found" });
    await expect(server.files.load("no-file", "thumb_sm")).rejects.toMatchObject({ problem: "file_missing" });
    expect(server.requests).toHaveLength(2);
  });

  it("같은 파일은 한 번만 받고, 기억할 수보다 많아지면 오래 안 쓴 것부터 놓아야 한다", async () => {
    const { files, requests, revoked } = loader([{ status: 200 }, { status: 200 }, { status: 200 }], { capacity: 2 });

    const [first, again] = await Promise.all([files.load("a", "thumb_sm"), files.load("a", "thumb_sm")]);
    expect(first).toBe(again);
    await files.load("b", "thumb_sm");
    await files.load("a", "thumb_sm");
    await files.load("c", "thumb_sm");

    expect(requests.map((request) => request.url)).toEqual(["/api/photos/a/thumb_sm", "/api/photos/b/thumb_sm", "/api/photos/c/thumb_sm"]);
    // a를 다시 썼으므로 b가 가장 오래 안 쓴 것이다.
    expect(revoked).toEqual(["blob:test/2"]);
  });

  it("한꺼번에 받는 수를 넘으면 앞의 것이 끝날 때까지 기다려야 한다", async () => {
    let running = 0;
    let most = 0;
    const releases: (() => void)[] = [];
    const fetch = (async () => {
      running += 1;
      most = Math.max(most, running);
      await new Promise<void>((resolve) => releases.push(resolve));
      running -= 1;
      return new Response("bytes", { status: 200 });
    }) as typeof globalThis.fetch;
    const files = createFileLoader({ fetch, concurrency: 2, createObjectURL: () => "blob:x", revokeObjectURL: () => {} });

    const all = Promise.all(["a", "b", "c", "d"].map((id) => files.load(id, "thumb_sm")));
    while (releases.length > 0 || running > 0) {
      await new Promise((resolve) => setTimeout(resolve, 0));
      releases.shift()?.();
    }
    await all;

    expect(most).toBe(2);
  });
});
