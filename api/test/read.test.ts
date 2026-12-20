import { describe, expect, it } from "vitest";
import { library } from "../seed/library.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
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
    expect(byId(body)).toStrictEqual(byId(expected));
  });
});

describe("GET /folders/:id/photos", () => {
  it("모든 폴더의 사진을 읽었을 때, 응답은 iOS 목데이터의 60장과 값과 형식이 모두 같아야 한다", async () => {
    const photos: Json[] = [];
    for (const folder of library.folders!) {
      const { body } = await server.request("GET", `/folders/${folder.id}/photos`);
      expect(body.every((photo: Json) => photo.folder_id === folder.id)).toBe(true);
      photos.push(...body);
    }

    expect(photos).toHaveLength(60);
    expect(byId(photos)).toStrictEqual(byId(library.photos!));
  });

  it("하위 폴더에만 사진이 있을 때, 응답은 에러가 아니라 빈 목록이어야 한다", async () => {
    expect(await server.request("GET", "/folders/folder-travel/photos")).toEqual({ status: 200, body: [] });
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
    const overridden = library.photos!.find((photo) => photo.location_override !== null)!;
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

describe("로컬 전용", () => {
  it.each(["https://api.example.com", "http://localhost.example.com"])(
    "로컬이 아닌 주소 %s로 열렸을 때, 모든 요청은 거절되어야 한다",
    async (origin) => {
      expect(await server.request("GET", `${origin}/folders`)).toEqual({ status: 403, body: { error: "local_only" } });
    },
  );
});
