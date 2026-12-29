import { describe, expect, it } from "vitest";
import { library } from "../seed/library.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
/** 목데이터에서 영상이 없거나 묶음이 아닌 사진, 편집하지 않은 사진은 키를 빼 두고, 서버는 null로 준다. 앱은 둘 다 없다고 읽는다. */
const servedPhotos = library.photos!.map(
  (photo) =>
    ({
      live_video_key: null,
      live_video_off_at: null,
      bundle_id: null,
      blur_score: null,
      edit_json: null,
      edited_from_id: null,
      edit_save_id: null,
      ...photo,
      // 목데이터의 EXIF는 모두 그 사진의 찍은 때와 맞게 적어 두었다. 규칙은 exifTakenAt.test.ts가 본다.
      taken_at_from_exif: photo.exif_json != null,
    }) as Json,
);
/**
 * 목록에는 EXIF 원문과 "새 사진으로 저장"의 id가 없고, 사진 한 장을 읽을 때만 있다.
 * 휴지통의 폴더 칸(`trash_folder_id`)은 목록에만 있다. 목데이터에는 폴더째 버린 사진이 없어 모두 null이다.
 */
const listedPhotos = servedPhotos.map(({ exif_json: _, edit_save_id: __, ...photo }) => ({ ...photo, trash_folder_id: null }) as Json);
const byId = (rows: Json[]) => rows.toSorted((a, b) => a.id.localeCompare(b.id));

describe("시드", () => {
  it("빈 DB에 마이그레이션과 시드를 넣었을 때, 모든 테이블의 행 수는 목데이터와 같아야 한다", async () => {
    const { DB } = await server.env();
    for (const [table, rows] of Object.entries(library)) {
      const count = await DB.prepare(`SELECT count(*) AS n FROM ${table}`).first("n");
      expect(count, table).toBe(rows.length);
    }
  });
});

describe("GET /folders", () => {
  it("폴더 목록을 읽었을 때, 응답은 iOS 목데이터와 값과 형식이 모두 같아야 한다", async () => {
    const { status, body } = await server.request("GET", "/folders");

    expect(status).toBe(200);
    // 받은 편지함은 마이그레이션이 만들어서 시각만 목데이터와 다르다.
    const expected = library.folders!.map((folder) =>
      folder.id === "folder-inbox" ? { ...folder, updated_at: expect.stringMatching(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/) } : folder,
    );
    expect(byId(body.items)).toStrictEqual(byId(expected));
  });
});

describe("GET /folders/:id/photos", () => {
  it("모든 폴더의 사진을 읽었을 때, 응답은 EXIF를 뺀 iOS 목데이터의 60장과 값과 형식이 모두 같아야 한다", async () => {
    const photos: Json[] = [];
    for (const folder of library.folders!) {
      const { body } = await server.request("GET", `/folders/${folder.id}/photos`);
      expect(body.items.every((photo: Json) => photo.folder_id === folder.id)).toBe(true);
      photos.push(...body.items);
    }

    expect(photos).toHaveLength(60);
    expect(byId(photos)).toStrictEqual(byId(listedPhotos));
  });

  it("하위 폴더에만 사진이 있을 때, 응답은 에러가 아니라 빈 목록이어야 한다", async () => {
    expect(await server.request("GET", "/folders/folder-travel/photos")).toEqual({
      status: 200,
      body: { items: [], next_cursor: null, revision: "0.0.0.0.0" },
    });
  });

  it("없는 폴더일 때, 응답은 빈 목록이 아니라 무엇이 없는지 알리는 404여야 한다", async () => {
    expect(await server.request("GET", "/folders/folder-none/photos")).toEqual({
      status: 404,
      body: { error: "folder_not_found", folder_ids: ["folder-none"] },
    });
  });
});

describe("GET /photos/:id", () => {
  it("사진 한 장을 읽었을 때, 위치를 바꾼 사진의 위치는 문자열이 아니라 객체여야 한다", async () => {
    const overridden = servedPhotos.find((photo) => photo.location_override !== null)!;
    const { body } = await server.request("GET", `/photos/${overridden.id}`);

    expect(body).toStrictEqual(overridden);
    expect(body.location_override).toEqual({ lat: expect.any(Number), lng: expect.any(Number) });
  });

  it("없는 사진일 때, 응답은 무엇이 없는지 알리는 404여야 한다", async () => {
    expect(await server.request("GET", "/photos/photo-none")).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["photo-none"] },
    });
  });
});

describe("GET /photos", () => {
  it("모든 사진을 읽었을 때, 응답은 EXIF와 휴지통 사진을 뺀 iOS 목데이터와 값과 형식이 모두 같아야 한다", async () => {
    await server.request("POST", "/photos/trash", { photo_ids: ["photo-01"] });
    const { body } = await server.request("GET", "/photos");

    expect(body.next_cursor).toBeNull();
    expect(byId(body.items)).toStrictEqual(byId(listedPhotos.filter(({ id }) => id !== "photo-01")));
  });
});

describe("사진에 딸린 정보", () => {
  const sorted = (rows: Json[]) => rows.map((row) => JSON.stringify(row, Object.keys(row).sort())).sort();
  const LISTS = [
    ["/photo-tags", "photo_tags"],
    ["/memos", "memos"],
    ["/links", "links"],
    ["/similar-groups", "similar_groups"],
    ["/similar-members", "similar_members"],
  ] as const;

  it.each(LISTS)("%s를 읽었을 때, 휴지통에 있는 사진의 것까지 iOS 목데이터와 값과 형식이 모두 같아야 한다", async (path, table) => {
    const photo_ids = library.photos!.map(({ id }) => id);
    await server.request("POST", "/photos/trash", { photo_ids, confirmed_count: 60 });
    const { status, body } = await server.request("GET", path);

    // 묶음을 누가 정했는지(`origin`)는 목데이터보다 서버에 먼저 생겼다. 목데이터의 묶음은 모두 폰이 계산한 것으로 본다.
    const expected = table === "similar_groups" ? library[table]!.map((group) => ({ ...group, origin: "auto" })) : library[table]!;

    expect([status, body.next_cursor]).toEqual([200, null]);
    expect(sorted(body.items)).toEqual(sorted(expected));
  });

  it("태그를 읽었을 때, 아무 사진에도 붙지 않은 태그까지 iOS 목데이터와 같아야 한다", async () => {
    const { DB } = await server.env();
    await DB.prepare("INSERT INTO tags (id, kind, name, status) VALUES ('tag-unused', 'topic', '안 쓴 태그', 'temporary')").run();
    // 목데이터에서 만든 날이 없는 태그는 키를 빼 두고, 서버는 null로 준다. 앱은 둘 다 만든 날이 없다고 읽는다.
    const expected = [...library.tags!, { id: "tag-unused", kind: "topic", name: "안 쓴 태그", status: "temporary" }].map((tag) => ({
      created_at: null,
      ...tag,
    }));

    expect(byId((await server.request("GET", "/tags")).body.items)).toStrictEqual(byId(expected));
  });

  it("풀어 둔 묶음일 때도, 목록에 나와야 한다", async () => {
    await (await server.env()).DB.prepare("UPDATE similar_groups SET stacked = 0").run();
    expect((await server.request("GET", "/similar-groups")).body.items).toEqual([expect.objectContaining({ stacked: false })]);
  });
});

// 로컬 설정이라도 localhost가 아닌 주소는 세션이 있어야 한다(src/auth/session.ts).
describe("로컬 전용", () => {
  it.each(["https://api.example.com", "http://localhost.example.com"])(
    "로컬이 아닌 주소 %s로 세션 없이 열렸을 때, 모든 요청은 거절되어야 한다",
    async (origin) => {
      expect(await server.request("GET", `${origin}/folders`)).toEqual({ status: 401, body: { error: "unauthorized" } });
    },
  );

  it.each([
    ...["/photos", "/photos/trash", "/photos/photo-01/original", "/photos/photo-01/thumb_sm", "/tags", "/photo-tags"],
    ...["/memos", "/links", "/similar-groups", "/similar-members"],
  ])("로컬이 아닌 주소로 %s를 읽었을 때도, 거절되어야 한다", async (path) => {
    expect(await server.request("GET", `https://api.example.com${path}`)).toEqual({ status: 401, body: { error: "unauthorized" } });
  });

  it.each([
    ["POST", "/tags"],
    ["PATCH", "/photo-tags"],
    ["POST", "/memos"],
    ["PATCH", "/memos/memo-1"],
    ["POST", "/memos/memo-1/remove"],
    ["POST", "/links"],
    ["PATCH", "/links/link-1"],
    ["POST", "/links/link-1/remove"],
  ])("로컬이 아닌 주소로 %s %s를 보냈을 때도, 거절되어야 한다", async (method, path) => {
    expect(await server.request(method, `https://api.example.com${path}`, {})).toEqual({ status: 401, body: { error: "unauthorized" } });
  });
});
