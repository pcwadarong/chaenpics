import { describe, expect, it } from "vitest";
import { purgeTrash } from "../src/jobs/purgeTrash.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const dismissed = async () => (await server.readAll("/cleanup/dismissed")).pages.flat();
const dismiss = (kind: string, target_id: string) => request("POST", "/cleanup/dismissed", { kind, target_id });
const undismiss = (kind: string, target_id: string) => request("POST", "/cleanup/dismissed/remove", { kind, target_id });
const revision = async () => (await request("GET", "/tags")).body.revision;
const sql = async (text: string) => (await server.env()).DB.prepare(text).run();
/** 서버를 거치지 않고 DB에 남은 줄. 서버를 다시 띄워도 남는 값이다. */
const stored = async () =>
  (await (await server.env()).DB.prepare("SELECT kind, target_id FROM dismissed_suggestions ORDER BY rowid").all<Json>()).results;

describe("정리 화면의 다시 추천 안 함", () => {
  it("사진과 묶음을 다시 추천 안 함으로 했을 때, 목록과 DB에 남고 분류마다 따로 있어야 한다", async () => {
    expect(await dismissed()).toEqual([]);

    const video = await dismiss("large_video", "photo-40");
    expect(video).toEqual({
      status: 200,
      body: { dismissed_suggestion: { kind: "large_video", target_id: "photo-40", dismissed_at: expect.stringMatching(/Z$/) } },
    });
    expect((await dismiss("similar_group", "group-1")).status).toBe(200);
    expect((await dismiss("blog_waiting", "photo-40")).status).toBe(200);

    expect(await dismissed()).toEqual([
      { kind: "large_video", target_id: "photo-40", dismissed_at: video.body.dismissed_suggestion.dismissed_at },
      { kind: "similar_group", target_id: "group-1", dismissed_at: expect.any(String) },
      { kind: "blog_waiting", target_id: "photo-40", dismissed_at: expect.any(String) },
    ]);
    expect(await stored()).toHaveLength(3);
  });

  it("같은 요청을 다시 보냈을 때, 결과가 같고 처음 시각이 바뀌지 않아야 한다", async () => {
    const first = await dismiss("screenshot", "photo-01");
    const again = await dismiss("screenshot", "photo-01");
    expect(again).toEqual(first);
    expect(await stored()).toHaveLength(1);

    expect(await undismiss("screenshot", "photo-01")).toEqual({ status: 200, body: { dismissed_suggestion: null } });
    expect(await undismiss("screenshot", "photo-01")).toEqual({ status: 200, body: { dismissed_suggestion: null } });
    expect(await dismissed()).toEqual([]);
  });

  it("되돌렸을 때, 그 분류의 줄만 없어지고 다른 분류와 인물 탭에서 숨긴 것은 남아야 한다", async () => {
    await sql("INSERT INTO dismissed_suggestions VALUES ('hidden_person', 'tag-mom', '2026-12-01T00:00:00Z')");
    await dismiss("large_video", "photo-40");
    await dismiss("blog_waiting", "photo-40");

    expect((await undismiss("large_video", "photo-40")).status).toBe(200);

    expect(await stored()).toEqual([
      { kind: "hidden_person", target_id: "tag-mom" },
      { kind: "blog_waiting", target_id: "photo-40" },
    ]);
    expect((await server.readAll("/people/hidden")).pages.flat()).toEqual([
      { kind: "hidden_person", target_id: "tag-mom", dismissed_at: "2026-12-01T00:00:00Z" },
    ]);
  });

  it("인물 탭에서 숨긴 것은 목록에 나오지 않고, 이 라우트로 바꿀 수도 없어야 한다", async () => {
    await sql("INSERT INTO dismissed_suggestions VALUES ('hidden_person', 'tag-mom', ''), ('hidden_face', 'face-a-1', '')");
    expect(await dismissed()).toEqual([]);

    for (const kind of ["hidden_person", "hidden_face", "unknown"]) {
      expect((await undismiss(kind, "tag-mom")).body.error).toBe("invalid_body");
      expect((await dismiss(kind, "face-a-1")).body.error).toBe("invalid_body");
    }
    expect(await stored()).toHaveLength(2);
  });

  it("휴지통에 있는 사진도 다시 추천 안 함으로 할 수 있어야 한다. 복구하면 그대로 빠져 있어야 하기 때문이다", async () => {
    await sql("UPDATE photos SET deleted_at = '2026-12-01T00:00:00Z' WHERE id = 'photo-40'");
    expect((await dismiss("large_video", "photo-40")).status).toBe(200);
    expect((await dismissed()).map(({ target_id }) => target_id)).toEqual(["photo-40"]);
  });

  it("없는 사진이면 404 photo_not_found, 없는 묶음이면 404 similar_group_not_found이고 아무것도 남지 않아야 한다", async () => {
    expect(await dismiss("large_video", "photo-none")).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["photo-none"] },
    });
    expect(await undismiss("screenshot", "photo-none")).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["photo-none"] },
    });
    // 묶음의 id를 사진 분류로 보내면 그런 사진이 없다.
    expect((await dismiss("large_video", "group-1")).body.error).toBe("photo_not_found");
    expect(await dismiss("similar_group", "photo-40")).toEqual({
      status: 404,
      body: { error: "similar_group_not_found", group_ids: ["photo-40"] },
    });
    expect(await stored()).toEqual([]);
  });

  it("켜거나 끄면 revision이 바뀌고, 이미 그 상태면 바뀌지 않아야 한다", async () => {
    const start = await revision();
    await dismiss("large_video", "photo-40");
    const afterDismiss = await revision();
    expect(afterDismiss).not.toBe(start);

    await dismiss("large_video", "photo-40");
    await undismiss("screenshot", "photo-40");
    expect(await revision()).toBe(afterDismiss);

    await undismiss("large_video", "photo-40");
    expect(await revision()).not.toBe(afterDismiss);
  });

  it("되돌리기 라우트로 되돌릴 수 없어야 한다. 앱은 반대 요청을 보낸다", async () => {
    await dismiss("large_video", "photo-40");
    const { change_id } = (await (await server.env()).DB.prepare("SELECT change_id FROM person_changes").first<Json>())!;
    expect((await request("POST", `/changes/${change_id}/undo`, {})).status).toBe(404);
    expect(await stored()).toHaveLength(1);
  });

  it("목록을 나눠 받는 사이에 바뀌면 409 list_changed, 다른 목록의 cursor면 400이어야 한다", async () => {
    await dismiss("screenshot", "photo-01");
    const { revision: before } = (await request("GET", "/cleanup/dismissed")).body;
    // 1,000줄을 채우지 않고 첫 장 뒤의 cursor를 만든다. 모양은 page.ts의 readPage가 정한다.
    const cursor = (revision: string, name = "cleanup_dismissed") => `?cursor=${encodeURIComponent(`${revision}-0-${name}`)}`;
    expect((await request("GET", `/cleanup/dismissed${cursor(before)}`)).status).toBe(200);
    expect((await request("GET", `/cleanup/dismissed${cursor(before, "hidden")}`)).body.error).toBe("invalid_cursor");

    await dismiss("screenshot", "photo-02");
    expect(await request("GET", `/cleanup/dismissed${cursor(before)}`)).toEqual({ status: 409, body: { error: "list_changed" } });
  });

  it("완전히 지운 사진과 없어진 묶음의 줄은, DB에 남아 있어도 목록에 나오지 않아야 한다", async () => {
    await sql(`INSERT INTO dismissed_suggestions VALUES
      ('large_video', 'photo-gone', ''), ('similar_group', 'group-gone', ''), ('screenshot', 'photo-01', '')`);
    expect((await dismissed()).map(({ target_id }) => target_id)).toEqual(["photo-01"]);
  });

  it("휴지통 비우기로 사진과 묶음이 없어졌을 때, 그 줄도 함께 없어져야 한다", async () => {
    await dismiss("large_video", "photo-40");
    await dismiss("similar_group", "group-1");
    await dismiss("screenshot", "photo-01");
    const { DB, BUCKET } = await server.env();
    const group = ["photo-40", "photo-45", "photo-46", "photo-47", "photo-48", "photo-49"];
    for (const id of group) {
      const photo = (await DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>())!;
      for (const key of [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key]) await BUCKET.put(key, id);
      await DB.prepare("UPDATE photos SET deleted_at = '2026-01-01T00:00:00Z' WHERE id = ?").bind(id).run();
    }
    const { purged_photo_ids } = await purgeTrash(await server.env(), { clock: () => Date.parse("2026-12-20T00:00:00Z") });
    expect(purged_photo_ids.sort()).toEqual(group);

    expect(await stored()).toEqual([{ kind: "screenshot", target_id: "photo-01" }]);
  });
});
