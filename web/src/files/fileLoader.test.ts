import { describe, expect, it } from "vitest";
import type { PhotoEdit } from "../edit/photoEdit.ts";
import { createFileLoader, FileLoadError, type FileLoaderOptions } from "./fileLoader.ts";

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

function loader(replies: Reply[], options: Partial<Pick<FileLoaderOptions, "capacity" | "concurrency" | "drawEdit">> = {}) {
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

describe("편집한 모습(docs/PHOTO_EDIT.md 4-2)", () => {
  const turned = '{"v":1,"turns":1}';

  /** 그린 결과는 받은 원본의 글과 편집을 이어 붙인 것이라, 어느 사진의 어느 편집인지 보인다. 끝낼 때를 시험이 정한다. */
  function painter() {
    const calls: { edit: PhotoEdit; wanted: () => boolean; finish: () => void; fail: (error: unknown) => void }[] = [];
    const drawEdit = (source: Blob, edit: PhotoEdit, wanted: () => boolean) =>
      new Promise<Blob>((resolve, reject) => {
        calls.push({
          edit,
          wanted,
          finish: () => void source.text().then((text) => resolve(new Blob([`${text}+turns${edit.turns}`]))),
          fail: reject,
        });
      });
    return { drawEdit, calls };
  }

  const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

  it("편집이 없거나, 모르는 버전이거나, 길이만 바꾼 사진은 그리지 않고 load와 같은 주소를 준다", async () => {
    const { drawEdit, calls } = painter();
    const { files, requests } = loader([{ status: 200 }, { status: 200 }, { status: 200 }], { drawEdit });

    await expect(files.picture({ id: "a", edit_json: null }, "thumb_sm")).resolves.toBe("blob:test/1");
    await expect(files.picture({ id: "b", edit_json: '{"v":2,"turns":1}' }, "thumb_sm")).resolves.toBe("blob:test/2");
    await expect(files.picture({ id: "c", edit_json: '{"v":1,"trim":{"start_ms":0,"end_ms":2000}}' }, "thumb_sm")).resolves.toBe(
      "blob:test/3",
    );
    await expect(files.load("a", "thumb_sm")).resolves.toBe("blob:test/1");
    expect(calls).toEqual([]);
    expect(requests).toHaveLength(3);
  });

  it("원본을 한 번 받아 그리고, 같은 편집은 다시 그리지 않으며 편집이 바뀌면 새로 그린다", async () => {
    const { drawEdit, calls } = painter();
    const { files, requests } = loader([{ status: 200, body: "A" }], { drawEdit });

    const first = files.picture({ id: "a", edit_json: turned }, "thumb_sm");
    const again = files.picture({ id: "a", edit_json: turned }, "thumb_sm");
    await settle();
    expect(calls).toHaveLength(1);
    calls[0]?.finish();
    await expect(first).resolves.toBe("blob:test/2");
    await expect(again).resolves.toBe("blob:test/2");
    await expect(files.picture({ id: "a", edit_json: turned }, "thumb_sm")).resolves.toBe("blob:test/2");

    const changed = files.picture({ id: "a", edit_json: '{"v":1,"turns":2}' }, "thumb_sm");
    await settle();
    expect(calls.map((call) => call.edit.turns)).toEqual([1, 2]);
    calls[1]?.finish();
    await expect(changed).resolves.toBe("blob:test/3");
    // 원본은 처음 한 번만 받았다.
    expect(requests).toHaveLength(1);
  });

  it("그리지 못하면 원본의 주소를 준다", async () => {
    const { drawEdit, calls } = painter();
    const { files } = loader([{ status: 200 }], { drawEdit });

    const shown = files.picture({ id: "a", edit_json: turned }, "thumb_sm");
    await settle();
    calls[0]?.fail(new Error("WebGL도 자바스크립트도 실패"));
    await expect(shown).resolves.toBe("blob:test/1");
  });

  it("원본을 받지 못하면 그리지 않고 이유를 그대로 준다", async () => {
    const { drawEdit, calls } = painter();
    const { files } = loader([{ status: 404, type: "application/xml" }], { drawEdit });

    await expect(files.picture({ id: "a", edit_json: turned }, "thumb_sm")).rejects.toMatchObject({ problem: "file_missing" });
    expect(calls).toEqual([]);
  });

  it("기다리는 쪽이 모두 그만두면 차례가 와도 그리지 않고, 하나라도 남아 있으면 그린다", async () => {
    const { drawEdit, calls } = painter();
    const { files } = loader([{ status: 200 }], { drawEdit });
    const left = new AbortController();
    const stays = new AbortController();

    const gone = files.picture({ id: "a", edit_json: turned }, "thumb_sm", left.signal);
    const kept = files.picture({ id: "a", edit_json: turned }, "thumb_sm", stays.signal);
    await settle();
    left.abort();
    await expect(gone).rejects.toMatchObject({ name: "AbortError" });
    expect(calls[0]?.wanted()).toBe(true);
    stays.abort();
    expect(calls[0]?.wanted()).toBe(false);
    await expect(kept).rejects.toMatchObject({ name: "AbortError" });
  });

  it("다른 사진의 그림을 주지 않는다: 늦게 끝난 그림은 그 사진의 키에만 남는다", async () => {
    const { drawEdit, calls } = painter();
    const drawn = new Map<string, Blob>();
    const tracking = createFileLoader({
      fetch: fakeFetch([
        { status: 200, body: "A" },
        { status: 200, body: "B" },
      ]).fetch,
      createObjectURL: (blob) => {
        const url = `blob:t/${drawn.size + 1}`;
        drawn.set(url, blob);
        return url;
      },
      drawEdit,
    });

    const a = tracking.picture({ id: "a", edit_json: turned }, "thumb_lg");
    const b = tracking.picture({ id: "b", edit_json: turned }, "thumb_lg");
    await settle();
    await settle();
    // B가 먼저 끝나고 A가 늦게 끝나도 각자의 그림이다.
    calls[1]?.finish();
    calls[0]?.finish();
    await expect(drawn.get(await b)?.text()).resolves.toBe("B+turns1");
    await expect(drawn.get(await a)?.text()).resolves.toBe("A+turns1");
  });
});

describe("작은 썸네일 남기기", () => {
  const settle = () => new Promise((resolve) => setTimeout(resolve, 0));
  /** 메모리에 두는 남김. 키는 실제처럼 사진 id와 sha256이다. */
  function memoryKeep(initial: Record<string, string> = {}) {
    const kept = new Map(Object.entries(initial).map(([key, text]) => [key, new Blob([text])]));
    const keep = {
      get: async (photoId: string, sha256: string) => kept.get(`${photoId}/${sha256}`) ?? null,
      put: async (photoId: string, sha256: string, blob: Blob) => void kept.set(`${photoId}/${sha256}`, blob),
      empty: async () => kept.clear(),
    };
    return { keep, kept };
  }

  it("남긴 것이 있으면 서버를 부르지 않아야 한다", async () => {
    const { keep } = memoryKeep({ "photo-40/aaa": "kept" });
    const server = fakeFetch([]);
    const files = createFileLoader({ fetch: server.fetch, keep, createObjectURL: () => "blob:k" });

    await expect(files.load("photo-40", "thumb_sm", "aaa")).resolves.toBe("blob:k");
    expect(server.requests).toEqual([]);
  });

  it("없으면 받아서 남겨야 한다", async () => {
    const { keep, kept } = memoryKeep();
    const server = fakeFetch([{ status: 200, body: "fresh" }]);
    const files = createFileLoader({ fetch: server.fetch, keep, createObjectURL: () => "blob:k" });

    await files.load("photo-40", "thumb_sm", "aaa");
    await settle();

    await expect(kept.get("photo-40/aaa")?.text()).resolves.toBe("fresh");
  });

  it("같은 id라도 sha256이 다르면 남긴 그림을 쓰지 않아야 한다", async () => {
    const { keep } = memoryKeep({ "photo-40/old": "old" });
    const server = fakeFetch([{ status: 200, body: "new" }]);
    const files = createFileLoader({ fetch: server.fetch, keep, createObjectURL: () => "blob:k" });

    await files.load("photo-40", "thumb_sm", "new");

    expect(server.requests).toHaveLength(1);
  });

  it("큰 썸네일과 sha256을 모르는 것은 남기지 않아야 한다", async () => {
    const { keep, kept } = memoryKeep();
    const server = fakeFetch([{ status: 200 }, { status: 200 }]);
    const files = createFileLoader({ fetch: server.fetch, keep, createObjectURL: () => "blob:k" });

    await files.load("photo-40", "thumb_lg", "aaa");
    await files.load("photo-41", "thumb_sm");
    await settle();

    expect(kept.size).toBe(0);
  });

  it("남긴 것을 읽지 못하면 서버에서 받아야 한다", async () => {
    const server = fakeFetch([{ status: 200 }]);
    const keep = { get: async () => null, put: async () => {}, empty: async () => {} };
    const files = createFileLoader({ fetch: server.fetch, keep, createObjectURL: () => "blob:k" });

    await expect(files.load("photo-40", "thumb_sm", "aaa")).resolves.toBe("blob:k");
  });
});
