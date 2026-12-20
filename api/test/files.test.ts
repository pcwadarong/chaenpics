import { describe, expect, it } from "vitest";
import app from "../src/index.ts";
import { library } from "../seed/library.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();

const CONTENT = "0123456789";
const photo = library.photos![0] as Json;
const video = library.photos!.find(({ mime }) => mime === "video/quicktime") as Json;

const store = async (key: string, content = CONTENT) => (await server.env()).BUCKET.put(key, content);
const read = async (path: string, headers: Record<string, string> = {}) => {
  const response = await server.fetch(`/photos/${path}`, { headers });
  return { status: response.status, headers: response.headers, text: await response.text() };
};

describe("GET /photos/:id/:file", () => {
  it.each([
    ["original", "r2_key", "image/heic"],
    ["thumb_sm", "thumb_sm_key", "image/jpeg"],
    ["thumb_lg", "thumb_lg_key", "image/jpeg"],
  ])("%s를 받았을 때, 그 파일의 바이트와 형식이 오고 오래 캐시할 수 있어야 한다", async (file, column, type) => {
    for (const key of ["r2_key", "thumb_sm_key", "thumb_lg_key"]) await store(photo[key], key);
    const { status, headers, text } = await read(`${photo.id}/${file}`);

    expect([status, text]).toEqual([200, column]);
    expect(Object.fromEntries(headers)).toMatchObject({
      "content-type": type,
      "content-length": String(column.length),
      "cache-control": "private, max-age=31536000, immutable",
      "accept-ranges": "bytes",
      "x-content-type-options": "nosniff",
      etag: expect.stringMatching(/^"[0-9a-f]{32}"$/),
    });
  });

  it("휴지통에 있는 사진일 때도, 파일을 주어야 한다", async () => {
    await store(photo.thumb_sm_key);
    await server.request("POST", "/photos/trash", { photo_ids: [photo.id] });

    expect(await read(`${photo.id}/thumb_sm`)).toMatchObject({ status: 200, text: CONTENT });
  });

  it("사진이 없는 것과 파일이 없는 것은, 앱이 구분할 수 있어야 한다", async () => {
    expect(await server.request("GET", "/photos/photo-none/original")).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["photo-none"] },
    });
    const missing = { status: 404, body: { error: "file_not_found", photo_id: photo.id, file: "original" } };
    expect(await server.request("GET", `/photos/${photo.id}/original`)).toEqual(missing);
    const ranged = await read(`${photo.id}/original`, { range: "bytes=5-" });
    expect([ranged.status, JSON.parse(ranged.text)]).toEqual([404, missing.body]);
  });

  it("정해진 세 파일이 아닌 이름일 때, R2에 그 키가 있어도 주지 않아야 한다", async () => {
    await store("secret");
    for (const file of ["secret", "r2_key", encodeURIComponent(photo.r2_key)]) {
      expect((await read(`${photo.id}/${file}`)).status, file).toBe(404);
    }
  });

  it("브라우저가 실행할 수 있는 형식으로 기록된 원본일 때, 그 형식으로 주지 않아야 한다", async () => {
    await store(photo.r2_key);
    const { DB } = await server.env();
    for (const mime of ["text/html", "image/svg+xml", "image/png\nx: y", "image/"]) {
      await DB.prepare("UPDATE photos SET mime = ? WHERE id = ?").bind(mime, photo.id).run();
      expect((await read(`${photo.id}/original`)).headers.get("content-type"), mime).toBe("application/octet-stream");
    }
  });

  it("R2가 준 스트림을 다 읽기 전에, 첫 조각을 먼저 주어야 한다", async () => {
    const { DB } = await server.env();
    let controller!: ReadableStreamDefaultController<Uint8Array>;
    const body = new ReadableStream<Uint8Array>({ start: (c) => void (controller = c) });
    const BUCKET = { get: async () => ({ body, size: 2, httpEtag: '"e"' }) };
    const response = await app.fetch(new Request(`http://localhost/photos/${photo.id}/original`), { DB, BUCKET });
    const reader = response.body!.getReader();

    controller.enqueue(new Uint8Array([1]));
    expect((await reader.read()).value).toEqual(new Uint8Array([1]));
    controller.enqueue(new Uint8Array([2]));
    controller.close();
    expect((await reader.read()).value).toEqual(new Uint8Array([2]));
  });
});

describe("다시 확인하기", () => {
  it("이미 받은 파일의 ETag를 보냈을 때, 내용 없이 304여야 한다", async () => {
    const { httpEtag } = (await store(photo.r2_key))!;
    for (const etag of [httpEtag, `W/${httpEtag}`, `"other", ${httpEtag}`]) {
      const { status, headers, text } = await read(`${photo.id}/original`, { "if-none-match": etag });
      expect([status, text, headers.get("etag")], etag).toEqual([304, "", httpEtag]);
    }
  });

  it.each(['"other"', "no-quotes", '"unclosed'])(
    "다른 ETag나 잘못된 값(%j)일 때, 에러 없이 전체를 주어야 한다",
    async (etag) => {
      await store(photo.r2_key);
      expect(await read(`${photo.id}/original`, { "if-none-match": etag })).toMatchObject({ status: 200, text: CONTENT });
    },
  );
});

describe("동영상 일부만 받기", () => {
  it.each([
    ["bytes=0-1", "01", "bytes 0-1/10"],
    ["bytes=4-", "456789", "bytes 4-9/10"],
    ["bytes=-3", "789", "bytes 7-9/10"],
    ["bytes=8-100", "89", "bytes 8-9/10"],
    ["bytes=-100", CONTENT, "bytes 0-9/10"],
  ])("%s를 요청했을 때, 그 부분만 206으로 주어야 한다", async (range, text, contentRange) => {
    await store(video.r2_key);
    const response = await read(`${video.id}/original`, { range });

    expect(response).toMatchObject({ status: 206, text });
    expect(response.headers.get("content-range")).toBe(contentRange);
    expect(response.headers.get("content-length")).toBe(String(text.length));
    expect(response.headers.get("content-type")).toBe("video/quicktime");
  });

  it.each(["bytes=10-", "bytes=99-100", "bytes=-0"])("파일에 없는 범위(%s)일 때, 416과 전체 크기를 주어야 한다", async (range) => {
    await store(video.r2_key);
    const { status, headers } = await read(`${video.id}/original`, { range });

    expect([status, headers.get("content-range")]).toEqual([416, "bytes */10"]);
  });

  it.each(["bytes=5-2", "bytes=0-1,4-5", "bytes=-", "items=0-1", "bytes=999999999999999999999999-"])(
    "다루지 않는 범위(%s)일 때, 전체를 주어야 한다",
    async (range) => {
      await store(video.r2_key);
      expect(await read(`${video.id}/original`, { range })).toMatchObject({ status: 200, text: CONTENT });
    },
  );

  it("이어받던 파일이 지금 파일과 다를 때, 조각이 섞이지 않게 전체를 주어야 한다", async () => {
    const { httpEtag } = (await store(video.r2_key))!;
    const resume = (etag: string) => read(`${video.id}/original`, { range: "bytes=4-", "if-range": etag });

    expect(await resume(httpEtag)).toMatchObject({ status: 206, text: "456789" });
    expect(await resume('"old"')).toMatchObject({ status: 200, text: CONTENT });
  });
});
