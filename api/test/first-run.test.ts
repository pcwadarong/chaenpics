import { expect, it } from "vitest";
import { useServer } from "./server.ts";

const server = useServer({ seed: false });

it("시드 없이 마이그레이션만 적용했을 때, 빈 받은 편지함이 있어 앱의 홈을 열 수 있어야 한다", async () => {
  expect(await server.request("GET", "/folders/inbox")).toEqual({ status: 200, body: { id: "folder-inbox" } });
  expect(await server.request("GET", "/folders/folder-inbox/photos")).toEqual({
    status: 200,
    body: { items: [], next_cursor: null, revision: "0.0.0.0.0" },
  });
  expect((await server.request("GET", "/folders")).body.items).toStrictEqual([
    {
      id: "folder-inbox",
      parent_id: null,
      name: "받은 편지함",
      sort_order: 0,
      cover_photo_id: null,
      offline_pinned: false,
      updated_at: expect.stringMatching(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/),
      blog_url: null,
    },
  ]);
});
