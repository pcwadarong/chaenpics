import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";
import app from "../src/index.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();

/** RAW와 JPEG를 함께 찍은 한 장. 사진 앱에서는 같은 사진(PHAsset)의 두 파일이라 `source_asset_id`가 같다. */
const files = {
  jpeg: { content: "단색 목데이터 JPEG", file_name: "IMG_0001.JPG", mime: "image/jpeg" },
  raw: { content: "단색 목데이터 RAW", file_name: "IMG_0001.DNG", mime: "image/x-adobe-dng" },
} as const;
type File = keyof typeof files;
const hash = (algorithm: string, text: string) => createHash(algorithm).update(text).digest("hex");
const sha256 = (file: File) => hash("sha256", files[file].content);
const BUNDLE = "bundle-0001";

const put = async ({ method, url, headers }: Json, body: string) => (await fetch(url, { method, headers, body })).status;

/** 앱처럼 주소를 받아 원본과 썸네일을 올린다. */
async function upload(file: File) {
  const { content, file_name } = files[file];
  const { original, thumb_sm, thumb_lg } = (await server.request("POST", "/uploads", { sha256: sha256(file), file_name })).body.uploads;
  expect([await put(original, content), await put(thumb_sm, "sm"), await put(thumb_lg, "lg")]).toEqual([200, 200, 200]);
}

const photoBody = (file: File, overrides: Json = {}) => {
  const { content, file_name, mime } = files[file];
  return {
    folder_id: "folder-inbox",
    sha256: sha256(file),
    file_name,
    mime,
    bytes: Buffer.byteLength(content),
    md5: hash("md5", content),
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
    lat: null,
    lng: null,
    location_override: null,
    place_name: null,
    source: "photo_library",
    source_asset_id: "asset-raw-pair",
    exif_json: null,
    bundle_id: BUNDLE,
    ...overrides,
  };
};
const record = (file: File, overrides: Json = {}) => server.request("POST", "/photos", photoBody(file, overrides));

/** RAW와 JPEG를 올리고 같은 묶음으로 기록한다. */
async function recordPair() {
  await upload("jpeg");
  await upload("raw");
  const jpeg = await record("jpeg");
  const raw = await record("raw");
  expect([jpeg.status, raw.status]).toEqual([201, 201]);
  return { jpeg: jpeg.body, raw: raw.body };
}

const inbox = async () => (await server.request("GET", "/folders/folder-inbox/photos")).body.items as Json[];
const bundleOf = async (id: string) => (await server.request("GET", `/photos/${id}`)).body.bundle_id;
/** 비우기를 요청한 지 24시간이 지난 것으로 만든다. 처음 보낸 요청은 지우지 않는다. */
const requestedLongAgo = async (id: string) =>
  (await server.env()).DB.prepare("UPDATE photos SET purge_requested_at = '2026-12-01T00:00:00Z' WHERE id = ?").bind(id).run();
const trash = (photo_ids: string[]) => server.request("POST", "/photos/trash", { photo_ids, confirmed_count: photo_ids.length });
const restore = (photo_ids: string[]) => server.request("POST", "/photos/restore", { photo_ids, confirmed_count: photo_ids.length });

describe("묶음 기록", () => {
  it("RAW와 JPEG를 같은 묶음 번호로 기록했을 때, 사진 두 장으로 기록되고 목록과 한 장 보기가 같은 번호를 주어야 한다", async () => {
    const { jpeg, raw } = await recordPair();

    expect(jpeg.id).not.toBe(raw.id);
    expect([jpeg.bundle_id, raw.bundle_id]).toEqual([BUNDLE, BUNDLE]);
    expect([jpeg.r2_key, raw.r2_key]).toEqual([`originals/${sha256("jpeg")}.jpg`, `originals/${sha256("raw")}.dng`]);
    const listed = (await inbox()).filter(({ bundle_id }) => bundle_id === BUNDLE).map(({ id }) => id);
    expect(listed.toSorted()).toEqual([jpeg.id, raw.id].toSorted());
    expect([await bundleOf(jpeg.id), await bundleOf(raw.id)]).toEqual([BUNDLE, BUNDLE]);
  });

  it("묶음 번호 없이 기록했을 때, 혼자인 사진으로 null을 주어야 한다", async () => {
    await upload("jpeg");
    const { bundle_id: _, ...body } = photoBody("jpeg");
    const { status, body: photo } = await server.request("POST", "/photos", body);

    expect([status, photo.bundle_id]).toEqual([201, null]);
    expect(await bundleOf(photo.id)).toBeNull();
  });

  it("묶음 번호가 빈 글자일 때, 400으로 거절해야 한다", async () => {
    await upload("jpeg");

    expect((await record("jpeg", { bundle_id: "" })).status).toBe(400);
  });

  it("묶음 번호가 있는데 사진 앱 id가 없을 때, 번호가 겹친 다른 사진과 묶일 수 있으므로 400으로 거절해야 한다", async () => {
    await upload("jpeg");
    await upload("raw");
    expect((await record("jpeg", { source_asset_id: null, bundle_id: BUNDLE })).status).toBe(400);
    expect((await record("raw", { source_asset_id: null, bundle_id: BUNDLE })).status).toBe(400);

    expect((await inbox()).some(({ bundle_id }) => bundle_id === BUNDLE)).toBe(false);
    expect((await record("jpeg", { source_asset_id: null, bundle_id: null })).status).toBe(201);
  });

  it.each([
    ["사진 앱 id가 다른", { source_asset_id: "asset-other" }],
    ["출처가 다른", { source: "film_scan" }],
  ])("같은 묶음 번호에 %s 사진을 기록할 때, 다른 사진과 섞이지 않게 기록하지 않아야 한다", async (_, overrides) => {
    const { jpeg } = await recordPair();
    await server.env().then(({ DB }) => DB.prepare("DELETE FROM photos WHERE sha256 = ?").bind(sha256("raw")).run());

    expect(await record("raw", overrides)).toEqual({ status: 409, body: { error: "bundle_mismatch", photo_ids: [jpeg.id] } });
    expect((await inbox()).some(({ sha256: hash }) => hash === sha256("raw"))).toBe(false);
  });

  it("휴지통에 있는 사진의 묶음 번호도, 출처가 다른 사진이 쓸 수 없어야 한다", async () => {
    await upload("jpeg");
    await upload("raw");
    const jpeg = (await record("jpeg")).body;
    await trash([jpeg.id]);

    expect((await record("raw", { source_asset_id: "asset-other" })).body.error).toBe("bundle_mismatch");
  });

  it("확인한 뒤 기록하기 전에 출처가 다른 사진이 같은 번호로 먼저 들어갔을 때도, 기록하지 않아야 한다", async () => {
    await upload("raw");
    const env = await server.env();
    const request = new Request("http://localhost/photos", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(photoBody("raw")),
    });
    // 묶음을 확인한 뒤 저장 키를 찾을 때, 다른 사진이 같은 번호로 먼저 기록된다.
    const bucket = {
      list: async (options: R2ListOptions) => {
        await env.DB.prepare("UPDATE photos SET bundle_id = ? WHERE id = 'photo-01'").bind(BUNDLE).run();
        return env.BUCKET.list(options);
      },
      head: (key: string) => env.BUCKET.head(key),
    };
    const response = await app.fetch(request, { ...env, BUCKET: bucket });

    expect([response.status, await response.json()]).toEqual([409, { error: "bundle_mismatch", photo_ids: ["photo-01"] }]);
    const recorded = await env.DB.prepare("SELECT count(*) AS n FROM photos WHERE sha256 = ?").bind(sha256("raw")).first("n");
    expect(recorded).toBe(0);
  });

  it("이미 기록된 사진을 다른 묶음 번호로 다시 보냈을 때, 번호를 바꾸지 않고 기록된 사진을 주어야 한다", async () => {
    const { jpeg } = await recordPair();

    expect(await record("jpeg", { bundle_id: "bundle-other" })).toEqual({ status: 200, body: jpeg });
  });
});

describe("묶음의 휴지통, 되살리기, 비우기", () => {
  it("하나만 휴지통에 넣었을 때, 다른 하나는 목록에 남아야 한다", async () => {
    const { jpeg, raw } = await recordPair();
    await trash([raw.id]);

    const ids = (await inbox()).map(({ id }) => id);
    expect(ids).toContain(jpeg.id);
    expect(ids).not.toContain(raw.id);
  });

  it("휴지통에서 되살렸을 때, 같은 묶음 번호로 다시 목록에 나와야 한다", async () => {
    const { jpeg, raw } = await recordPair();
    await trash([jpeg.id, raw.id]);
    await restore([raw.id]);

    const listed = (await inbox()).filter(({ bundle_id }) => bundle_id === BUNDLE).map(({ id }) => id);
    expect(listed).toEqual([raw.id]);
    await restore([jpeg.id]);
    expect((await inbox()).filter(({ bundle_id }) => bundle_id === BUNDLE)).toHaveLength(2);
  });

  it("하나를 비웠을 때, 그 사진의 파일만 지워지고 다른 하나는 사진 정보와 원본이 남아야 한다", async () => {
    const { jpeg, raw } = await recordPair();
    await trash([raw.id]);
    const { deleted_at } = (await server.request("GET", `/photos/${raw.id}`)).body;
    await requestedLongAgo(raw.id);

    const { status, body } = await server.request("POST", "/photos/purge", { photos: [{ id: raw.id, deleted_at }], confirmed_count: 1 });

    expect([status, body.purged_photo_ids]).toEqual([200, [raw.id]]);
    const { BUCKET } = await server.env();
    expect(await BUCKET.head(raw.r2_key)).toBeNull();
    expect(await BUCKET.head(jpeg.r2_key)).not.toBeNull();
    expect(await BUCKET.head(jpeg.thumb_sm_key)).not.toBeNull();
    expect((await server.request("GET", `/photos/${raw.id}`)).status).toBe(404);
    expect((await server.request("GET", `/photos/${jpeg.id}`)).body).toStrictEqual({ ...jpeg, exif_json: null });
  });

  it("하나를 비운 뒤 그 파일을 다시 기록했을 때, 같은 묶음 번호로 다시 묶여야 한다", async () => {
    const { jpeg, raw } = await recordPair();
    await trash([raw.id]);
    const { deleted_at } = (await server.request("GET", `/photos/${raw.id}`)).body;
    await requestedLongAgo(raw.id);
    await server.request("POST", "/photos/purge", { photos: [{ id: raw.id, deleted_at }], confirmed_count: 1 });

    await upload("raw");
    const again = await record("raw");

    expect([again.status, again.body.bundle_id]).toEqual([201, BUNDLE]);
    expect((await inbox()).filter(({ bundle_id }) => bundle_id === BUNDLE).map(({ id }) => id).toSorted()).toEqual(
      [jpeg.id, again.body.id].toSorted(),
    );
  });
});
