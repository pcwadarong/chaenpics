import { inspect } from "node:util";
import { afterEach, describe, expect, it, vi } from "vitest";
import app from "../src/index.ts";
import { library } from "../seed/library.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
afterEach(() => void vi.restoreAllMocks());

const CONTENT = "0123456789";
const photo = library.photos![0] as Json;

const store = async (key: string, content = CONTENT) => (await server.env()).BUCKET.put(key, content);
const open = (path: string) => server.fetch(`/photos/${path}`, { redirect: "manual" });
/** 넘겨받은 R2 주소. */
const signedUrl = async (path = `${photo.id}/original`) => new URL((await open(path)).headers.get("location")!);
const typeOf = async (path?: string) => (await signedUrl(path)).searchParams.get("response-content-type");

describe("GET /photos/:id/:file", () => {
  it.each([
    ["original", "r2_key", "image/heic"],
    ["thumb_sm", "thumb_sm_key", "image/jpeg"],
    ["thumb_lg", "thumb_lg_key", "image/jpeg"],
  ])("%s를 요청했을 때, 저장하지 않는 응답으로 넘기고 따라가면 그 파일이 와야 한다", async (file, column, type) => {
    for (const key of ["r2_key", "thumb_sm_key", "thumb_lg_key"]) await store(photo[key], key);
    const response = await open(`${photo.id}/${file}`);

    expect([response.status, response.headers.get("cache-control")]).toEqual([302, "no-store"]);
    expect(await response.text()).toBe("");
    expect(await typeOf(`${photo.id}/${file}`)).toBe(type);
    const followed = await fetch(response.headers.get("location")!);
    expect([followed.status, await followed.text()]).toEqual([200, column]);
  });

  it("라이브 포토의 영상을 요청했을 때, QuickTime으로 서명해 넘기고 영상이 없는 사진은 서버가 404로 알려야 한다", async () => {
    const key = `live/${"a".repeat(64)}.mov`;
    await store(key, "영상");
    const { DB } = await server.env();
    await DB.prepare("UPDATE photos SET kind = 'live', live_video_key = ? WHERE id = ?").bind(key, photo.id).run();
    const response = await open(`${photo.id}/live_video`);

    expect([response.status, response.headers.get("cache-control")]).toEqual([302, "no-store"]);
    expect(await typeOf(`${photo.id}/live_video`)).toBe("video/quicktime");
    expect(await (await fetch(response.headers.get("location")!)).text()).toBe("영상");
    const other = library.photos![1]!.id as string;
    expect(await server.request("GET", `/photos/${other}/live_video`)).toEqual({
      status: 404,
      body: { error: "live_video_not_found", photo_ids: [other] },
    });
  });

  it.each([
    ["dng", "image/x-adobe-dng"],
    ["cr3", "application/octet-stream"],
  ])("RAW(%s)를 요청했을 때, 원본처럼 서명해 넘기고 RAW가 없는 사진은 서버가 404로 알려야 한다", async (extension, type) => {
    const key = `raw/${"b".repeat(64)}.${extension}`;
    await store(key, "RAW");
    const { DB } = await server.env();
    await DB.prepare("UPDATE photos SET raw_key = ?, raw_bytes = 3 WHERE id = ?").bind(key, photo.id).run();
    const response = await open(`${photo.id}/raw`);

    expect([response.status, response.headers.get("cache-control")]).toEqual([302, "no-store"]);
    expect(await typeOf(`${photo.id}/raw`)).toBe(type);
    expect(await (await fetch(response.headers.get("location")!)).text()).toBe("RAW");
    const other = library.photos![1]!.id as string;
    expect(await server.request("GET", `/photos/${other}/raw`)).toEqual({
      status: 404,
      body: { error: "raw_not_found", photo_ids: [other] },
    });
  });

  it("휴지통에 있는 사진일 때도, 파일을 받을 수 있어야 한다", async () => {
    await store(photo.thumb_sm_key);
    await server.request("POST", "/photos/trash", { photo_ids: [photo.id] });

    expect(await (await fetch(await signedUrl(`${photo.id}/thumb_sm`))).text()).toBe(CONTENT);
  });

  it("사진이 없으면 서버의 JSON, 파일이 없으면 R2의 XML이 와서, 앱이 구분할 수 있어야 한다", async () => {
    expect(await server.request("GET", "/photos/photo-none/original")).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["photo-none"] },
    });
    const missing = await fetch(await signedUrl());
    expect([missing.status, missing.headers.get("content-type")]).toEqual([404, "application/xml"]);
    expect(await missing.text()).toContain("<Code>NoSuchKey</Code>");
  });

  it("정해진 세 파일이 아닌 이름일 때, R2에 그 키가 있어도 넘기지 않아야 한다", async () => {
    await store("secret");
    for (const file of ["secret", "r2_key", encodeURIComponent(photo.r2_key)]) {
      expect((await open(`${photo.id}/${file}`)).status, file).toBe(404);
    }
  });

  it.each(["image/jpeg", "image/png", "video/quicktime", "video/mp4"])(
    "원본이 %s로 기록됐을 때, 그 형식으로 서명하고 R2가 파일을 주어야 한다",
    async (mime) => {
      await store(photo.r2_key);
      await (await server.env()).DB.prepare("UPDATE photos SET mime = ? WHERE id = ?").bind(mime, photo.id).run();

      expect(await typeOf()).toBe(mime);
      expect(await (await fetch(await signedUrl())).text()).toBe(CONTENT);
    },
  );

  it("브라우저가 실행할 수 있는 형식으로 기록된 원본일 때, 그 형식으로 서명하지 않아야 한다", async () => {
    const { DB } = await server.env();
    for (const mime of ["text/html", "image/svg+xml", "image/x-svg+xml", "image/a+xml", "image/png\nx: y", "image/"]) {
      await DB.prepare("UPDATE photos SET mime = ? WHERE id = ?").bind(mime, photo.id).run();
      expect(await typeOf(), mime).toBe("application/octet-stream");
    }
  });

  it("넘긴 주소로 일부만 요청했을 때, R2가 그 부분만 주어야 한다", async () => {
    await store(photo.r2_key);
    const part = await fetch(await signedUrl(), { headers: { range: "bytes=4-6" } });

    expect([part.status, part.headers.get("content-range"), await part.text()]).toEqual([206, "bytes 4-6/10", "456"]);
  });
});

describe("서명된 내려받기 주소", () => {
  it("다른 메서드로 썼을 때, R2가 거절하고 파일은 그대로여야 한다", async () => {
    await store(photo.r2_key);
    const url = await signedUrl();
    for (const method of ["PUT", "POST", "DELETE"]) {
      expect((await fetch(url, { method, body: method === "DELETE" ? undefined : "x" })).status, method).toBe(403);
    }
    expect(await (await (await server.env()).BUCKET.get(photo.r2_key))!.text()).toBe(CONTENT);
  });

  it("키, 형식, 만료 시간을 바꿨을 때, R2가 거절해야 한다", async () => {
    await store(photo.r2_key);
    await store(photo.thumb_sm_key);
    const changes: ((url: URL) => void)[] = [
      (url) => void (url.pathname = url.pathname.replace(photo.r2_key, photo.thumb_sm_key)),
      (url) => url.searchParams.set("response-content-type", "text/html"),
      (url) => url.searchParams.set("X-Amz-Expires", "604800"),
    ];
    expect((await fetch(await signedUrl())).status).toBe(200);
    for (const change of changes) {
      const url = await signedUrl();
      change(url);
      expect((await fetch(url)).status, url.search).toBe(403);
    }
  });

  it.each([
    [4, 200],
    [6, 403],
  ])("받은 지 %s분 된 주소로 요청했을 때, R2의 응답은 %s이어야 한다", async (minutes, status) => {
    await store(photo.r2_key);
    const env = await server.env();
    const { origin } = await signedUrl();
    vi.useFakeTimers({ toFake: ["Date"], now: Date.now() - minutes * 60 * 1000 });
    const request = new Request(`${origin}/photos/${photo.id}/original`);
    const response = await Promise.resolve(app.fetch(request, env)).finally(() => vi.useRealTimers());

    expect((await fetch(response.headers.get("location")!)).status).toBe(status);
  });

  it("성공하든 실패하든, 주소와 키는 로그에 남지 않아야 한다", async () => {
    const logs = (["log", "info", "warn", "error", "debug"] as const).map((level) =>
      vi.spyOn(console, level).mockImplementation(() => {}),
    );
    const env = await server.env();
    const ask = (overrides: Json = {}) =>
      app.fetch(new Request(`http://localhost/photos/${photo.id}/original`), { ...env, DB: env.DB, ...overrides });

    expect((await ask()).status).toBe(302);
    expect((await ask({ R2_S3_ENDPOINT: "http://[" })).status).toBe(500);
    const logged = logs.flatMap(({ mock }) => mock.calls.flat()).map((value) => inspect(value)).join("\n");
    expect(logged).not.toContain(photo.sha256);
    expect(logged).not.toContain("X-Amz-");
  });
});
