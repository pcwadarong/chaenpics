import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";
import app from "../src/index.ts";
import { purgeTrash } from "../src/jobs/purgeTrash.ts";
import { library } from "../seed/library.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();

const content = "단색 목데이터 원본";
const sha256 = createHash("sha256").update(content).digest("hex");
const md5 = createHash("md5").update(content).digest("hex");
const bytes = Buffer.byteLength(content);

const issue = (file_name = "IMG_0001.HEIC") => server.request("POST", "/uploads", { sha256, file_name });

/** 앱처럼 서버가 준 주소로 R2에 직접 올린다. */
const put = async ({ method, url, headers }: Json, body: string) =>
  (await fetch(url, { method, headers, body })).status;

async function uploadAll() {
  const { original, thumb_sm, thumb_lg } = (await issue()).body.uploads;
  expect([await put(original, content), await put(thumb_sm, "sm"), await put(thumb_lg, "lg")]).toEqual([200, 200, 200]);
}

const newPhoto = {
  folder_id: "folder-inbox",
  sha256,
  mime: "image/heic",
  bytes,
  md5,
  width: 4032,
  height: 3024,
  duration_ms: null,
  kind: "photo",
  favorite: false,
  film_stock: null,
  roll_no: null,
  taken_at_original: "2026-12-19T15:30:00Z",
  taken_at_override: null,
  tz_offset: 540,
  lat: 37.5663,
  lng: 126.9779,
  location_override: null,
  place_name: null,
  source: "photo_library",
  source_asset_id: "asset-new",
  file_name: "IMG_0001.HEIC",
  exif_json: '{"Make": "Apple"}',
};

describe("POST /uploads", () => {
  it("받은 주소로 올렸을 때, 파일은 내용 해시로 정한 키에 받은 바이트 그대로 있어야 한다", async () => {
    await uploadAll();

    const { BUCKET } = await server.env();
    const stored = await BUCKET.get(`originals/${sha256}.heic`);
    expect(await stored!.text()).toBe(content);
    expect(await BUCKET.head(`thumbs/sm/${sha256}.jpg`)).not.toBeNull();
    expect(await BUCKET.head(`thumbs/lg/${sha256}.jpg`)).not.toBeNull();
  });

  it("같은 주소로 두 번 올렸을 때, 두 번째는 거절되고 처음 파일이 그대로여야 한다", async () => {
    const { original, thumb_sm } = (await issue()).body.uploads;
    await put(original, content);
    await put(thumb_sm, "처음");

    const { BUCKET } = await server.env();
    const first = await BUCKET.head(`originals/${sha256}.heic`);
    expect(await put(original, content)).toBe(412);
    expect(await put(thumb_sm, "다른 내용")).toBe(412);
    expect((await BUCKET.head(`originals/${sha256}.heic`))!.version).toBe(first!.version);
    expect(await (await BUCKET.get(`thumbs/sm/${sha256}.jpg`))!.text()).toBe("처음");
  });

  it("덮어쓰기를 막는 헤더를 뺐을 때, 파일이 있든 없든 올릴 수 없어야 한다", async () => {
    const { original } = (await issue()).body.uploads;
    const { "if-none-match": _, ...headers } = original.headers;

    expect(await put({ ...original, headers }, content)).toBe(403);
  });

  it("해시와 다른 내용을 올렸을 때, 파일은 저장되지 않아야 한다", async () => {
    const { original } = (await issue()).body.uploads;

    expect(await put(original, "깨진 파일")).toBe(400);
    expect(await (await server.env()).BUCKET.head(`originals/${sha256}.heic`)).toBeNull();
  });

  it("올리다 멈췄을 때, 아직 없는 파일의 주소만 다시 주어야 한다", async () => {
    await put((await issue()).body.uploads.original, content);

    expect((await issue()).body).toEqual({
      status: "upload",
      uploads: { original: null, thumb_sm: expect.any(Object), thumb_lg: expect.any(Object) },
    });
  });

  it.each([
    ["a.HEIC", "b.heif"],
    ["a.jfif", "b.jpg"],
    ["a.mov", "b.mp4"],
  ])("%s로 올린 내용이 %s로 또 왔을 때, 원본은 한 벌이고 그 원본으로 기록해야 한다", async (first, second) => {
    const { original, thumb_sm, thumb_lg } = (await issue(first)).body.uploads;
    await put(original, content);
    await put(thumb_sm, "sm");
    await put(thumb_lg, "lg");

    expect((await issue(second)).body.uploads).toEqual({ original: null, thumb_sm: null, thumb_lg: null });
    const { status, body } = await server.request("POST", "/photos", { ...newPhoto, file_name: second });
    expect([status, body.file_name]).toEqual([201, second]);
    const { objects } = await (await server.env()).BUCKET.list({ prefix: "originals/" });
    expect(objects.map(({ key }) => key)).toEqual([body.r2_key]);
  });

  it("이미 기록된 사진일 때, 주소 대신 그 사진을 주고 휴지통에 있는 것도 알 수 있어야 한다", async () => {
    const existing = library.photos![0]!;
    const body = { sha256: existing.sha256, file_name: "다른 이름.heic" };
    expect((await server.request("POST", "/uploads", body)).body).toStrictEqual({
      status: "exists",
      photo: { live_video_key: null, raw_key: null, raw_bytes: null, ...existing },
    });

    await server.request("POST", "/photos/trash", { photo_ids: [existing.id] });
    expect((await server.request("POST", "/uploads", body)).body.photo.deleted_at).not.toBeNull();
  });

  it.each([
    { sha256: "../originals/x", file_name: "a.heic" },
    { sha256: sha256.toUpperCase(), file_name: "a.heic" },
    { sha256, file_name: "확장자없음" },
    { sha256, file_name: "a.he/ic" },
  ])("키로 쓸 수 없는 값 %o일 때, 400으로 거절해야 한다", async (body) => {
    expect((await server.request("POST", "/uploads", body)).status).toBe(400);
  });
});

describe("POST /photos", () => {
  const record = (overrides: Json = {}) => server.request("POST", "/photos", { ...newPhoto, ...overrides });

  it("업로드를 마치고 기록했을 때, 사진은 폴더에 나오고 필수 값이 모두 채워져야 한다", async () => {
    await uploadAll();
    const { status, body } = await record();

    expect(status).toBe(201);
    const { md5: _, ...stored } = newPhoto;
    expect(body).toStrictEqual({
      ...stored,
      id: expect.any(String),
      r2_key: `originals/${sha256}.heic`,
      thumb_sm_key: `thumbs/sm/${sha256}.jpg`,
      thumb_lg_key: `thumbs/lg/${sha256}.jpg`,
      live_video_key: null,
      raw_key: null,
      raw_bytes: null,
      // 긴 장소 이름은 올릴 때 받지 않고, 앱이 좌표로 찾아 PATCH /photos로 채운다.
      place_detail: null,
      imported_at: expect.stringMatching(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/),
      deleted_at: null,
    });
    expect((await server.request("GET", "/folders/folder-inbox/photos")).body.items).toContainEqual({ ...body, exif_json: undefined });
  });

  it("같은 사진을 두 번 기록했을 때, 새로 만들지 않고 처음 사진을 주어야 한다", async () => {
    await uploadAll();
    const first = await record();
    const second = await record({ folder_id: "folder-keep" });

    expect(second).toStrictEqual({ status: 200, body: first.body });
    expect((await server.request("GET", "/folders/folder-keep/photos")).body.items).toHaveLength(6);
  });

  it("같은 사진을 동시에 기록했을 때도, 사진은 한 장이어야 한다", async () => {
    await uploadAll();
    const responses = await Promise.all(Array.from({ length: 5 }, () => record()));

    expect(new Set(responses.map(({ body }) => body.id)).size).toBe(1);
    expect(responses.filter(({ status }) => status === 201)).toHaveLength(1);
  });

  it("파일이 다 올라가지 않았을 때, 기록하지 않고 빠진 파일을 알려야 한다", async () => {
    await put((await issue()).body.uploads.original, content);

    expect(await record()).toEqual({
      status: 409,
      body: { error: "upload_incomplete", missing: ["thumb_sm", "thumb_lg"] },
    });
    expect((await server.request("GET", "/folders/folder-inbox/photos")).body.items).toHaveLength(10);
  });

  /** R2의 응답만 바꿔 서버 코드를 직접 부른다. */
  async function recordWith(bucket: (real: R2Bucket) => Json, overrides: Json = {}) {
    const { DB, BUCKET } = await server.env();
    const request = new Request("http://localhost/photos", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ ...newPhoto, ...overrides }),
    });
    const real = { list: (options: R2ListOptions) => BUCKET.list(options), head: (key: string) => BUCKET.head(key) };
    const response = await app.fetch(request, { DB, BUCKET: { ...real, ...bucket(BUCKET) } });
    return { status: response.status, body: (await response.json()) as Json };
  }

  it("두 기록 요청이 모두 새 사진으로 본 뒤 하나가 먼저 들어갔을 때, 나중 요청도 그 사진을 주어야 한다", async () => {
    await uploadAll();
    let first: ReturnType<typeof record> | undefined;
    const second = await recordWith((real) => ({
      head: async (key: string) => {
        await (first ??= record());
        return real.head(key);
      },
    }));

    expect(second).toStrictEqual({ status: 200, body: (await first!).body });
  });

  it("다른 요청이 먼저 들어간 뒤 원본이 없어졌을 때, 이미 있는 사진이라고 성공으로 답하지 않아야 한다", async () => {
    await uploadAll();
    let heads = 0;
    const second = await recordWith((real) => ({
      head: async (key: string) => {
        // 새 사진으로 보고 하는 확인(파일 3개와 원본 비교)까지만 원본이 있다.
        if (++heads === 4) await record();
        return heads > 4 ? null : real.head(key);
      },
    }));

    expect(heads).toBe(5);
    expect(second).toEqual({ status: 409, body: { error: "upload_incomplete", missing: ["original"] } });
  });

  it.each([{ bytes: 999 }, { md5: "0".repeat(32) }, { bytes: 999, md5: "0".repeat(32) }])(
    "올라간 원본이 폰의 원본과 다를 때(%o), 새 사진이든 이미 기록된 사진이든 성공으로 답하지 않아야 한다",
    async (overrides) => {
      await uploadAll();
      const mismatch = { status: 409, body: { error: "original_mismatch", stored_bytes: bytes, stored_md5: md5 } };

      expect(await record(overrides)).toEqual(mismatch);
      expect((await server.request("GET", "/folders/folder-inbox/photos")).body.items).toHaveLength(10);
      expect((await record()).status).toBe(201);
      expect(await record(overrides)).toEqual(mismatch);
    },
  );

  it("이미 기록된 사진을 다른 확장자로 다시 보냈을 때, 요청의 키가 아니라 기록된 r2_key의 원본을 확인해야 한다", async () => {
    await uploadAll();
    const { body: recorded } = await record();
    const other = `originals/${sha256}.heif`;
    const heads: string[] = [];
    const again = await recordWith(
      (real) => ({
        list: async () => ({ objects: [{ key: other }] }),
        head: async (key: string) => {
          heads.push(key);
          return key === other ? { size: 1, checksums: {} } : real.head(key);
        },
      }),
      { file_name: "IMG_0001.heif" },
    );

    expect(again).toStrictEqual({ status: 200, body: recorded });
    expect(heads).toEqual([recorded.r2_key]);
  });

  it("이미 기록된 사진인데 R2에 원본이 없을 때, 값이 맞아도 성공으로 답하지 않아야 한다", async () => {
    await uploadAll();
    await record();

    expect(await recordWith(() => ({ head: async () => null }))).toEqual({
      status: 409,
      body: { error: "upload_incomplete", missing: ["original"] },
    });
  });

  it("R2에 원본의 md5가 없을 때, 확인할 수 없으므로 새 사진이든 이미 기록된 사진이든 성공으로 답하지 않아야 한다", async () => {
    await uploadAll();
    const withoutMd5 = () => ({ head: async () => ({ size: bytes, checksums: {} }) });
    const mismatch = { status: 409, body: { error: "original_mismatch", stored_bytes: bytes, stored_md5: null } };

    expect(await recordWith(withoutMd5)).toEqual(mismatch);
    await record();
    expect(await recordWith(withoutMd5)).toEqual(mismatch);
  });

  it("필수 값이 없거나 앱이 모르는 종류일 때, 400으로 거절해야 한다", async () => {
    for (const overrides of [{ mime: null }, { file_name: undefined }, { kind: "raw" }, { lat: null }, { exif_json: "가".repeat(170_000) }]) {
      expect((await record(overrides)).status, JSON.stringify(overrides)).toBe(400);
    }
    expect((await record({ folder_id: "folder-none" })).status).toBe(404);
  });
});

describe("라이브 포토", () => {
  const video = "단색 목데이터 영상";
  const liveVideo = {
    sha256: createHash("sha256").update(video).digest("hex"),
    bytes: Buffer.byteLength(video),
    md5: createHash("md5").update(video).digest("hex"),
  };
  const videoKey = `live/${liveVideo.sha256}.mov`;
  const livePhoto = { ...newPhoto, kind: "live", live_video: liveVideo };
  const issueLive = () => server.request("POST", "/uploads", { sha256, file_name: "IMG_0001.HEIC", live_video_sha256: liveVideo.sha256 });
  const record = (overrides: Json = {}) => server.request("POST", "/photos", { ...livePhoto, ...overrides });
  const inboxCount = async () => (await server.request("GET", "/folders/folder-inbox/photos")).body.items.length;

  async function uploadLive({ withVideo = true } = {}) {
    const { original, thumb_sm, thumb_lg, live_video } = (await issueLive()).body.uploads;
    expect([await put(original, content), await put(thumb_sm, "sm"), await put(thumb_lg, "lg")]).toEqual([200, 200, 200]);
    if (withVideo) expect(await put(live_video, video)).toBe(200);
  }

  it("영상의 해시를 함께 보냈을 때만, 영상을 내용 해시로 정한 키에 올릴 주소를 주어야 한다", async () => {
    expect((await issue()).body.uploads).not.toHaveProperty("live_video");
    await uploadLive();

    expect(await (await (await server.env()).BUCKET.get(videoKey))!.text()).toBe(video);
    expect((await issueLive()).body.uploads).toEqual({ original: null, thumb_sm: null, thumb_lg: null, live_video: null });
  });

  it("영상의 해시와 다른 내용을 올렸을 때, 영상은 저장되지 않아야 한다", async () => {
    const { live_video } = (await issueLive()).body.uploads;

    expect(await put(live_video, "다른 영상")).toBe(400);
    expect(await (await server.env()).BUCKET.head(videoKey)).toBeNull();
  });

  it("원본과 영상을 모두 올리고 기록했을 때, 한 장으로 기록되고 영상을 받을 수 있어야 한다", async () => {
    await uploadLive();
    const { status, body } = await record();

    expect([status, body.kind, body.live_video_key]).toEqual([201, "live", videoKey]);
    expect(body).not.toHaveProperty("live_video");
    expect(await inboxCount()).toBe(11);
    const response = await server.fetch(`/photos/${body.id}/live_video`, { redirect: "manual" });
    expect(await (await fetch(response.headers.get("location")!)).text()).toBe(video);
    expect(await record()).toStrictEqual({ status: 200, body });
  });

  it("영상을 올리지 않았을 때, 라이브 포토로 기록하지 않고 빠진 파일을 알려야 한다", async () => {
    await uploadLive({ withVideo: false });

    expect(await record()).toEqual({ status: 409, body: { error: "upload_incomplete", missing: ["live_video"] } });
    expect(await inboxCount()).toBe(10);
  });

  it.each([{ kind: "live", live_video: undefined }, { kind: "photo" }])(
    "라이브 포토인데 영상이 없거나 아닌데 영상이 있을 때(%o), 400으로 거절해야 한다",
    async (overrides) => {
      await uploadLive();

      expect((await record(overrides)).status).toBe(400);
      expect(await inboxCount()).toBe(10);
    },
  );

  it.each([{ bytes: 1 }, { md5: "0".repeat(32) }])(
    "올라간 영상이 폰의 영상과 다를 때(%o), 새 사진이든 이미 기록된 사진이든 성공으로 답하지 않아야 한다",
    async (overrides) => {
      await uploadLive();
      const mismatch = {
        status: 409,
        body: { error: "live_video_mismatch", stored_bytes: liveVideo.bytes, stored_md5: liveVideo.md5 },
      };
      const wrong = { live_video: { ...liveVideo, ...overrides } };

      expect(await record(wrong)).toEqual(mismatch);
      expect(await inboxCount()).toBe(10);
      expect((await record()).status).toBe(201);
      expect(await record(wrong)).toEqual(mismatch);
    },
  );

  it("영상 없이 기록된 사진을 라이브 포토로 다시 보냈을 때, 영상이 없으므로 성공으로 답하지 않아야 한다", async () => {
    await uploadLive();
    const { body: photo } = await server.request("POST", "/photos", newPhoto);

    expect(await record()).toEqual({ status: 409, body: { error: "live_video_not_recorded", photo_ids: [photo.id] } });
  });

  it("영상이 없는 사진으로 다시 보냈을 때, 이미 기록된 라이브 포토를 주어야 한다", async () => {
    await uploadLive();
    const { body } = await record();

    expect(await server.request("POST", "/photos", newPhoto)).toStrictEqual({ status: 200, body });
  });

  it("같은 영상을 쓰는 사진을 휴지통 비우기가 맡았을 때, 영상이 지워질 수 있으므로 기록하지 않아야 한다", async () => {
    await uploadLive();
    const { DB } = await server.env();
    await DB.prepare("UPDATE photos SET kind = 'live', live_video_key = ?, purge_run_id = 'run' WHERE id = 'photo-01'")
      .bind(videoKey)
      .run();

    expect(await record()).toEqual({ status: 409, body: { error: "live_video_purging" } });
    expect(await inboxCount()).toBe(10);

    await DB.prepare("UPDATE photos SET purge_run_id = NULL WHERE id = 'photo-01'").run();
    expect((await record()).status).toBe(201);
  });

  it("같은 영상을 쓰는 사진을 휴지통 비우기가 맡았을 때, 영상을 다시 올릴 주소도 주지 않아야 한다", async () => {
    await uploadLive({ withVideo: false });
    const { DB } = await server.env();
    await DB.prepare("UPDATE photos SET kind = 'live', live_video_key = ?, purge_run_id = 'run' WHERE id = 'photo-01'")
      .bind(videoKey)
      .run();

    expect(await issueLive()).toEqual({ status: 409, body: { error: "live_video_purging" } });
    expect((await issue()).body.status).toBe("upload");
  });

  it("영상을 확인한 뒤 기록하기 전에 같은 영상을 쓰는 사진의 비우기가 끝났을 때, 성공으로 답하지 않고 영상을 다시 올려 기록할 수 있어야 한다", async () => {
    await uploadLive();
    const env = await server.env();
    // 같은 영상을 쓰는 오래전에 버린 라이브 포토. 비우기에 필요한 원본과 썸네일도 넣는다.
    await env.DB.prepare(
      "UPDATE photos SET kind = 'live', live_video_key = ?, deleted_at = '2026-01-01T00:00:00Z' WHERE id = 'photo-01'",
    )
      .bind(videoKey)
      .run();
    const trashed = (await env.DB.prepare("SELECT * FROM photos WHERE id = 'photo-01'").first<Json>())!;
    for (const key of [trashed.r2_key, trashed.thumb_sm_key, trashed.thumb_lg_key]) await env.BUCKET.put(key, "목");

    let videoHeads = 0;
    const request = new Request("http://localhost/photos", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(livePhoto),
    });
    const bucket = {
      list: (options: R2ListOptions) => env.BUCKET.list(options),
      head: async (key: string) => {
        const found = await env.BUCKET.head(key);
        // 빠진 파일 확인, 폰의 영상과 비교. 그 직후에 비우기가 끝까지 돈다.
        if (key === videoKey && ++videoHeads === 2) {
          expect((await purgeTrash(env)).purged_photo_ids).toEqual(["photo-01"]);
        }
        return found;
      },
    };
    const response = await app.fetch(request, { ...env, BUCKET: bucket });

    expect([response.status, await response.json()]).toEqual([409, { error: "upload_incomplete", missing: ["live_video"] }]);
    expect(await env.BUCKET.head(videoKey)).toBeNull();

    // 앱은 처음부터 다시 한다. 기록된 사진이 있어도 빠진 영상의 주소를 받는다.
    const { body } = await issueLive();
    expect(body).toEqual({
      status: "upload",
      uploads: { original: null, thumb_sm: null, thumb_lg: null, live_video: expect.any(Object) },
    });
    expect(await put(body.uploads.live_video, video)).toBe(200);
    const { status, body: photo } = await record();
    expect([status, photo.live_video_key, photo.deleted_at]).toEqual([200, videoKey, null]);
    expect((await issueLive()).body).toEqual({ status: "exists", photo });
  });
});

describe("RAW와 함께 찍은 사진", () => {
  const rawContent = "단색 목데이터 RAW";
  const raw = {
    sha256: createHash("sha256").update(rawContent).digest("hex"),
    file_name: "IMG_0001.DNG",
    bytes: Buffer.byteLength(rawContent),
    md5: createHash("md5").update(rawContent).digest("hex"),
  };
  const rawKey = `raw/${raw.sha256}.dng`;
  const rawPhoto = { ...newPhoto, mime: "image/jpeg", file_name: "IMG_0001.JPG", raw };
  const issueRaw = (overrides: Json = {}) =>
    server.request("POST", "/uploads", { sha256, file_name: "IMG_0001.JPG", raw_sha256: raw.sha256, raw_file_name: raw.file_name, ...overrides });
  const record = (overrides: Json = {}) => server.request("POST", "/photos", { ...rawPhoto, ...overrides });
  const inboxCount = async () => (await server.request("GET", "/folders/folder-inbox/photos")).body.items.length;

  async function uploadRaw({ withRaw = true } = {}) {
    const { original, thumb_sm, thumb_lg, raw: rawUpload } = (await issueRaw()).body.uploads;
    expect([await put(original, content), await put(thumb_sm, "sm"), await put(thumb_lg, "lg")]).toEqual([200, 200, 200]);
    if (withRaw) expect(await put(rawUpload, rawContent)).toBe(200);
  }

  it("RAW의 해시와 이름을 함께 보냈을 때만, RAW를 내용 해시로 정한 키에 올릴 주소를 주어야 한다", async () => {
    expect((await issue()).body.uploads).not.toHaveProperty("raw");
    await uploadRaw();

    expect(await (await (await server.env()).BUCKET.get(rawKey))!.text()).toBe(rawContent);
    expect((await issueRaw()).body.uploads).toEqual({ original: null, thumb_sm: null, thumb_lg: null, raw: null });
  });

  it("RAW의 해시와 다른 내용을 올렸을 때, RAW는 저장되지 않아야 한다", async () => {
    const { raw: rawUpload } = (await issueRaw()).body.uploads;

    expect(await put(rawUpload, "다른 RAW")).toBe(400);
    expect(await (await server.env()).BUCKET.head(rawKey)).toBeNull();
  });

  it.each([
    { raw_file_name: undefined },
    { raw_sha256: undefined },
    { raw_file_name: "확장자없음" },
    { raw_sha256: "../originals/x" },
  ])("RAW의 해시와 이름이 짝이 안 맞거나 키로 쓸 수 없을 때(%o), 400으로 거절해야 한다", async (overrides) => {
    expect((await issueRaw(overrides)).status).toBe(400);
  });

  it("원본과 RAW를 모두 올리고 기록했을 때, JPEG 한 장으로 기록되고 RAW와 그 크기를 받을 수 있어야 한다", async () => {
    await uploadRaw();
    const { status, body } = await record();

    expect([status, body.kind, body.r2_key, body.raw_key, body.raw_bytes]).toEqual([201, "photo", `originals/${sha256}.jpg`, rawKey, raw.bytes]);
    expect(body).not.toHaveProperty("raw");
    expect(await inboxCount()).toBe(11);
    expect((await server.request("GET", "/folders/folder-inbox/photos")).body.items).toContainEqual({ ...body, exif_json: undefined });
    const response = await server.fetch(`/photos/${body.id}/raw`, { redirect: "manual" });
    expect(await (await fetch(response.headers.get("location")!)).text()).toBe(rawContent);
    expect(await record()).toStrictEqual({ status: 200, body });
  });

  it("라이브 포토가 RAW와 함께 왔을 때, 영상과 RAW를 모두 한 줄에 기록해야 한다", async () => {
    const video = "단색 목데이터 영상";
    const liveVideo = {
      sha256: createHash("sha256").update(video).digest("hex"),
      bytes: Buffer.byteLength(video),
      md5: createHash("md5").update(video).digest("hex"),
    };
    const { uploads } = (await issueRaw({ live_video_sha256: liveVideo.sha256 })).body;
    for (const [upload, body] of [[uploads.original, content], [uploads.thumb_sm, "sm"], [uploads.thumb_lg, "lg"], [uploads.live_video, video], [uploads.raw, rawContent]]) {
      expect(await put(upload, body)).toBe(200);
    }
    const { status, body } = await record({ kind: "live", live_video: liveVideo });

    expect([status, body.live_video_key, body.raw_key]).toEqual([201, `live/${liveVideo.sha256}.mov`, rawKey]);
  });

  it("RAW를 올리지 않았을 때, 기록하지 않고 빠진 파일을 알려야 한다", async () => {
    await uploadRaw({ withRaw: false });

    expect(await record()).toEqual({ status: 409, body: { error: "upload_incomplete", missing: ["raw"] } });
    expect(await inboxCount()).toBe(10);
  });

  it.each([{ bytes: 1 }, { md5: "0".repeat(32) }])(
    "올라간 RAW가 폰의 RAW와 다를 때(%o), 새 사진이든 이미 기록된 사진이든 성공으로 답하지 않아야 한다",
    async (overrides) => {
      await uploadRaw();
      const mismatch = { status: 409, body: { error: "raw_mismatch", stored_bytes: raw.bytes, stored_md5: raw.md5 } };
      const wrong = { raw: { ...raw, ...overrides } };

      expect(await record(wrong)).toEqual(mismatch);
      expect(await inboxCount()).toBe(10);
      expect((await record()).status).toBe(201);
      expect(await record(wrong)).toEqual(mismatch);
    },
  );

  it("RAW 없이 기록된 사진을 RAW와 함께 다시 보냈을 때, RAW가 없으므로 성공으로 답하지 않아야 한다", async () => {
    await uploadRaw();
    const { body: photo } = await record({ raw: undefined });

    expect(photo.raw_key).toBeNull();
    expect(await record()).toEqual({ status: 409, body: { error: "raw_not_recorded", photo_ids: [photo.id] } });
  });

  it("RAW 없이 다시 보냈을 때, 이미 기록된 RAW 사진을 주어야 한다", async () => {
    await uploadRaw();
    const { body } = await record();

    expect(await record({ raw: undefined })).toStrictEqual({ status: 200, body });
  });

  it("기록된 사진인데 R2에 RAW가 없을 때, 받은 이름의 확장자가 달라도 기록된 키로 RAW만 다시 올릴 주소를 주어야 한다", async () => {
    await uploadRaw({ withRaw: false });
    // 기록 중에 같은 RAW를 쓰는 사진의 비우기가 끝나 RAW만 없어진 사진.
    const { body: photo } = await record({ raw: undefined });
    const { DB, BUCKET } = await server.env();
    await DB.prepare("UPDATE photos SET raw_key = ?, raw_bytes = ? WHERE id = ?").bind(rawKey, raw.bytes, photo.id).run();

    const { body } = await issueRaw({ raw_file_name: "IMG_0001.raw" });
    expect(body).toEqual({ status: "upload", uploads: { original: null, thumb_sm: null, thumb_lg: null, raw: expect.any(Object) } });
    expect(await put(body.uploads.raw, rawContent)).toBe(200);
    expect(await BUCKET.head(rawKey)).not.toBeNull();
    expect((await record()).status).toBe(200);
  });

  it("기록된 사진의 RAW가 R2에 없고 같은 RAW를 쓰는 사진을 비우는 중일 때, 받은 이름의 확장자가 달라도 주소를 주지 않아야 한다", async () => {
    await uploadRaw({ withRaw: false });
    const { body: photo } = await record({ raw: undefined });
    const { DB } = await server.env();
    await DB.prepare("UPDATE photos SET raw_key = ?, raw_bytes = ? WHERE id = ?").bind(rawKey, raw.bytes, photo.id).run();
    await DB.prepare("UPDATE photos SET raw_key = ?, purge_run_id = 'run' WHERE id = 'photo-02'").bind(rawKey).run();

    // 받은 이름(.raw)으로 키를 정하면 비우는 중인 사진의 키(.dng)와 달라 막음을 지난다.
    expect(await issueRaw({ raw_file_name: "IMG_0001.raw" })).toEqual({ status: 409, body: { error: "raw_purging" } });
  });

  it("같은 RAW를 쓰는 사진을 휴지통 비우기가 맡았을 때, 기록하지도 다시 올릴 주소를 주지도 않아야 한다", async () => {
    await uploadRaw();
    const { DB } = await server.env();
    await DB.prepare("UPDATE photos SET raw_key = ?, purge_run_id = 'run' WHERE id = 'photo-02'").bind(rawKey).run();

    expect(await issueRaw()).toEqual({ status: 409, body: { error: "raw_purging" } });
    expect(await record()).toEqual({ status: 409, body: { error: "raw_purging" } });
    expect(await inboxCount()).toBe(10);

    await DB.prepare("UPDATE photos SET purge_run_id = NULL WHERE id = 'photo-02'").run();
    expect((await record()).status).toBe(201);
  });

  it("RAW를 확인한 뒤 기록하기 전에 같은 RAW를 쓰는 사진의 비우기가 끝났을 때, 성공으로 답하지 않고 RAW를 다시 올려 기록할 수 있어야 한다", async () => {
    await uploadRaw();
    const env = await server.env();
    // 같은 RAW를 쓰는 오래전에 버린 사진. 비우기에 필요한 원본과 썸네일도 넣는다.
    await env.DB.prepare("UPDATE photos SET raw_key = ?, deleted_at = '2026-01-01T00:00:00Z' WHERE id = 'photo-01'")
      .bind(rawKey)
      .run();
    const trashed = (await env.DB.prepare("SELECT * FROM photos WHERE id = 'photo-01'").first<Json>())!;
    for (const key of [trashed.r2_key, trashed.thumb_sm_key, trashed.thumb_lg_key]) await env.BUCKET.put(key, "목");

    let rawHeads = 0;
    const request = new Request("http://localhost/photos", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(rawPhoto),
    });
    const bucket = {
      list: (options: R2ListOptions) => env.BUCKET.list(options),
      head: async (key: string) => {
        const found = await env.BUCKET.head(key);
        // 빠진 파일 확인, 폰의 RAW와 비교. 그 직후에 비우기가 끝까지 돈다.
        if (key === rawKey && ++rawHeads === 2) {
          expect((await purgeTrash(env)).purged_photo_ids).toEqual(["photo-01"]);
        }
        return found;
      },
    };
    const response = await app.fetch(request, { ...env, BUCKET: bucket });

    expect([response.status, await response.json()]).toEqual([409, { error: "upload_incomplete", missing: ["raw"] }]);
    expect(await env.BUCKET.head(rawKey)).toBeNull();

    // 앱은 처음부터 다시 한다. 기록된 사진이 있어도 빠진 RAW의 주소를 받는다.
    const { body } = await issueRaw();
    expect(body).toEqual({
      status: "upload",
      uploads: { original: null, thumb_sm: null, thumb_lg: null, raw: expect.any(Object) },
    });
    expect(await put(body.uploads.raw, rawContent)).toBe(200);
    const { status, body: photo } = await record();
    expect([status, photo.raw_key, photo.deleted_at]).toEqual([200, rawKey, null]);
    expect((await issueRaw()).body).toEqual({ status: "exists", photo });
  });
});
