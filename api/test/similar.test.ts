import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { purgeTrash } from "../src/jobs/purgeTrash.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();

// 실패를 흉내 내면 purgeTrash가 에러를 로그로 남긴다.
beforeEach(() => void vi.spyOn(console, "error").mockImplementation(() => {}));
afterEach(() => void vi.restoreAllMocks());

/** 시드의 묶음. photo-46이 대표이자 남길 사진이다. */
const SEED_GROUP = "group-1";
const SEED_PHOTOS = ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"];

type Member = { photo_id: string; distance: number; keep: boolean };
const member = (photo_id: string, distance = 0.1, keep = false): Member => ({ photo_id, distance, keep });
/** 첫 장이 남길 사진인 묶음. */
const group = (...ids: string[]) => ({ members: ids.map((id, index) => member(id, index === 0 ? 0 : 0.1 * index, index === 0)) });

const upload = (photo_ids: string[], groups: { members: Member[] }[], change_id: string = crypto.randomUUID()) =>
  server.request("POST", "/similar-groups", { change_id, photo_ids, groups });
const manual = (photo_ids: string[], cover_photo_id: string, change_id: string = crypto.randomUUID()) =>
  server.request("POST", "/similar-groups/manual", { change_id, photo_ids, cover_photo_id });
const edit = (id: string, values: Json, change_id: string = crypto.randomUUID()) =>
  server.request("PATCH", `/similar-groups/${id}`, { change_id, ...values });
const remove = (id: string, photo_id: string, change_id: string = crypto.randomUUID()) =>
  server.request("POST", `/similar-groups/${id}/members/remove`, { change_id, photo_id });
const undo = (changeId: string) => server.request("POST", `/changes/${changeId}/undo`, {});
const trash = (photo_ids: string[]) => server.request("POST", "/photos/trash", { photo_ids, confirmed_count: photo_ids.length });

/** 묶음과 구성원 전체. 앱이 받는 모양 그대로, 사진 id 순으로. */
async function state() {
  const groups = (await server.readAll("/similar-groups")).pages.flat();
  const members = (await server.readAll("/similar-members")).pages.flat();
  return Object.fromEntries(
    groups
      .sort((a, b) => a.id.localeCompare(b.id))
      .map(({ id, ...rest }) => [
        id,
        {
          ...rest,
          members: members
            .filter(({ group_id }) => group_id === id)
            .map(({ photo_id, keep }) => (keep ? `${photo_id}*` : photo_id))
            .sort(),
        },
      ]),
  );
}
/** 사진마다 들어 있는 묶음. 한 사진은 한 묶음에만 있어야 한다. */
async function groupOf() {
  const members = (await server.readAll("/similar-members")).pages.flat();
  const ids = members.map(({ photo_id }) => photo_id);
  expect(new Set(ids).size).toBe(ids.length);
  return Object.fromEntries(members.map(({ photo_id, group_id }) => [photo_id, group_id]));
}
const revision = async () => (await server.request("GET", "/similar-groups")).body.revision as string;

describe("POST /similar-groups(폰이 계산한 묶음 올리기)", () => {
  it("계산한 묶음을 올렸을 때, 남길 사진이 대표인 자동 묶음이 생기고 revision이 바뀌어야 한다", async () => {
    const before = await revision();
    const { status, body } = await upload(["photo-01", "photo-02", "photo-03"], [group("photo-02", "photo-01", "photo-03")]);

    expect(status).toBe(200);
    expect(body.similar_groups).toEqual([{ id: expect.any(String), stacked: true, cover_photo_id: "photo-02", origin: "auto" }]);
    expect(body.similar_members.map(({ photo_id, keep }: Json) => [photo_id, keep])).toEqual([
      ["photo-02", true],
      ["photo-01", false],
      ["photo-03", false],
    ]);
    expect([body.removed_group_ids, body.skipped_photo_ids]).toEqual([[], []]);
    expect((await state())[body.similar_groups[0].id]).toEqual({
      stacked: true,
      cover_photo_id: "photo-02",
      origin: "auto",
      members: ["photo-01", "photo-02*", "photo-03"],
    });
    expect(await revision()).not.toBe(before);
  });

  it("응답을 못 받아 같은 change_id로 다시 보냈을 때, 묶음을 또 만들지 않고 처음 결과를 줘야 한다", async () => {
    const changeId = crypto.randomUUID();
    const first = await upload(["photo-01", "photo-02"], [group("photo-01", "photo-02")], changeId);
    const again = await upload(["photo-01", "photo-02"], [group("photo-01", "photo-02")], changeId);

    expect(again).toEqual({ status: 200, body: { ...first.body, replayed: true, undone: false } });
    expect(Object.keys(await state())).toHaveLength(2);
  });

  it("같은 change_id로 다른 묶음을 보냈을 때, 409 change_id_reused여야 한다", async () => {
    const changeId = crypto.randomUUID();
    await upload(["photo-01", "photo-02"], [group("photo-01", "photo-02")], changeId);

    expect((await upload(["photo-01", "photo-03"], [group("photo-01", "photo-03")], changeId)).body.error).toBe("change_id_reused");
  });

  it("다시 계산해 올렸을 때, 계산한 사진이 든 자동 묶음은 새 묶음으로 바뀌고 다른 묶음은 그대로여야 한다", async () => {
    const other = (await upload(["photo-01", "photo-02"], [group("photo-01", "photo-02")])).body.similar_groups[0].id;
    const { body } = await upload(["photo-45", "photo-46", "photo-47"], [group("photo-47", "photo-45")]);

    expect(body.removed_group_ids).toEqual([SEED_GROUP]);
    expect(body.skipped_photo_ids).toEqual([]);
    const groups = await state();
    expect(Object.keys(groups).sort()).toEqual([other, body.similar_groups[0].id].sort());
    // 계산하지 않은 사진(photo-48, 49)도 지운 묶음에 있었으니 묶음에서 빠진다.
    expect(groups[body.similar_groups[0].id].members).toEqual(["photo-45", "photo-47*"]);
  });

  it("직접 만든 묶음과 푼 묶음이 있을 때, 다시 계산해 올려도 그대로이고 그 사진은 새 묶음에 넣지 않아야 한다", async () => {
    const made = (await manual(["photo-01", "photo-02"], "photo-01")).body.group_id;
    await edit(SEED_GROUP, { stacked: false });
    const kept = await state();

    const { body } = await upload(
      ["photo-01", "photo-02", "photo-03", "photo-04", "photo-45", "photo-46"],
      [group("photo-01", "photo-03"), group("photo-46", "photo-04"), group("photo-02", "photo-45")],
    );

    expect(body.removed_group_ids).toEqual([]);
    expect(body.skipped_photo_ids).toEqual(["photo-01", "photo-02", "photo-03", "photo-04", "photo-45", "photo-46"]);
    expect(body.similar_groups).toEqual([]);
    expect(await state()).toEqual(kept);
    expect(Object.keys(kept).sort()).toEqual([made, SEED_GROUP].sort());
  });

  it("정리 화면에서 다시 추천 안 함으로 한 묶음이 있을 때, 다시 계산해 올려도 지우지 않아야 한다", async () => {
    await server.request("POST", "/cleanup/dismissed", { kind: "similar_group", target_id: SEED_GROUP });

    const { body } = await upload(["photo-45", "photo-46", "photo-01"], [group("photo-45", "photo-01")]);

    expect(body.removed_group_ids).toEqual([]);
    expect(body.skipped_photo_ids).toEqual(["photo-01", "photo-45"]);
    expect(Object.keys(await state())).toEqual([SEED_GROUP]);
  });

  describe("다시 추천 안 함 뒤에 가져온 사진", () => {
    const dismiss = (id: string) => server.request("POST", "/cleanup/dismissed", { kind: "similar_group", target_id: id });
    const dismissedIds = async () => (await server.readAll("/cleanup/dismissed")).pages.flat().map(({ target_id }) => target_id);
    /** 다시 추천 안 함보다 늦게 가져온 사진으로 만든다. 시드의 사진은 모두 그 전에 가져왔다. */
    async function importLater(...ids: string[]) {
      const { DB } = await server.env();
      await DB.prepare("UPDATE photos SET imported_at = '2999-01-01T00:00:00Z' WHERE id IN (SELECT value FROM json_each(?))")
        .bind(JSON.stringify(ids))
        .run();
    }

    it("그 사진이 묶음의 사진과 새로 묶였을 때, 묶음 전체가 새 사진과 함께 새 id로 다시 보여야 한다", async () => {
      await dismiss(SEED_GROUP);
      await importLater("photo-01");
      const { token } = (await server.request("GET", "/sync")).body;

      const { body } = await upload([...SEED_PHOTOS, "photo-01"], [group("photo-46", "photo-45", "photo-47", "photo-48", "photo-49", "photo-01")]);

      expect(body.removed_group_ids).toEqual([SEED_GROUP]);
      expect(body.skipped_photo_ids).toEqual([]);
      const [made] = Object.entries(await state());
      expect(made![1]).toEqual({
        stacked: true,
        cover_photo_id: "photo-46",
        origin: "auto",
        members: ["photo-01", "photo-45", "photo-46*", "photo-47", "photo-48", "photo-49"],
      });
      // 옛 묶음의 다시 추천 안 함 줄은 가리키는 묶음이 없어 읽을 때 걸러진다. 옛 앱도 `/sync`로 같은 것을 받는다.
      expect(await dismissedIds()).toEqual([]);
      const changed = (await server.request("GET", `/sync?${new URLSearchParams({ since: token })}`)).body;
      expect(changed.similar.group_ids.sort()).toEqual([made![0], SEED_GROUP].sort());
      expect(changed.dismissed_suggestions).toEqual([]);
    });

    it("다시 보인 묶음을 또 다시 추천 안 함으로 했을 때, 같은 사진으로 다시 계산해도 숨어 있어야 한다", async () => {
      await dismiss(SEED_GROUP);
      await importLater("photo-01");
      await upload([...SEED_PHOTOS, "photo-01"], [group("photo-46", "photo-45", "photo-47", "photo-48", "photo-49", "photo-01")]);
      const made = (await groupOf())["photo-01"]!;
      await dismiss(made);
      // 시험의 새 사진은 먼 앞날에 가져온 것으로 두었으니, 다시 누른 때도 그 뒤로 맞춘다.
      const { DB } = await server.env();
      await DB.prepare("UPDATE dismissed_suggestions SET dismissed_at = '2999-06-01T00:00:00Z' WHERE target_id = ?").bind(made).run();
      const before = await state();

      const { body } = await upload([...SEED_PHOTOS, "photo-01"], [group("photo-46", "photo-45", "photo-47", "photo-01")]);

      expect(body.removed_group_ids).toEqual([]);
      expect(await state()).toEqual(before);
      expect(await dismissedIds()).toEqual([made]);
    });

    it.each([
      ["기준값이 바뀌어 옛 사진과만 새로 묶였을 때", async () => {}, [...SEED_PHOTOS, "photo-02"]],
      ["복구한 옛 사진과 새로 묶였을 때", async () => {
        await trash(["photo-02"]);
        await server.request("POST", "/photos/restore", { photo_ids: ["photo-02"] });
      }, [...SEED_PHOTOS, "photo-02"]],
      ["새 사진이 휴지통에 있을 때", async () => {
        await importLater("photo-02");
        await trash(["photo-02"]);
      }, [...SEED_PHOTOS, "photo-02"]],
      ["새 사진이 묶음의 사진과 다른 새 묶음에 들었을 때", async () => importLater("photo-02"), SEED_PHOTOS],
      ["새 사진이 직접 묶은 묶음에 있을 때", async () => {
        await manual(["photo-02", "photo-04"], "photo-02");
        await importLater("photo-02");
      }, [...SEED_PHOTOS, "photo-02"]],
    ])("%s, 묶음을 그대로 두어야 한다", async (_, arrange, withSeed) => {
      await dismiss(SEED_GROUP);
      await arrange();
      const before = await state();

      const groups = [group(...withSeed), ...(withSeed.includes("photo-02") ? [] : [group("photo-02", "photo-03")])];
      const { body } = await upload([...SEED_PHOTOS, "photo-02", "photo-03"], groups);

      expect(body.removed_group_ids).toEqual([]);
      expect((await state())[SEED_GROUP]).toEqual(before[SEED_GROUP]);
      expect(await dismissedIds()).toEqual([SEED_GROUP]);
    });

    /** photo-20, photo-21로 자동 묶음을 만들어 다시 추천 안 함으로 한다. `late`면 두 장은 시드의 묶음을 숨긴 뒤에 가져왔고 묶음은 그 뒤에 숨겼다. */
    async function hiddenPair(late: boolean) {
      await upload(["photo-20", "photo-21"], [group("photo-20", "photo-21")]);
      const id = (await groupOf())["photo-20"]!;
      await dismiss(id);
      if (late) {
        await importLater("photo-20", "photo-21");
        const { DB } = await server.env();
        await DB.prepare("UPDATE dismissed_suggestions SET dismissed_at = '2999-06-01T00:00:00Z' WHERE target_id = ?").bind(id).run();
      }
      return id;
    }

    it("늦게 가져온 사진이 그대로 남는 다른 숨긴 묶음에만 있을 때, 두 묶음 모두 숨긴 채 두어야 한다", async () => {
      await dismiss(SEED_GROUP);
      const other = await hiddenPair(true);
      await importLater("photo-30");
      const before = await state();

      const { body } = await upload(
        [...SEED_PHOTOS, "photo-20", "photo-21", "photo-30"],
        [group(...SEED_PHOTOS, "photo-20", "photo-21")],
      );

      expect(body.removed_group_ids).toEqual([]);
      expect(await state()).toEqual(before);
      expect((await dismissedIds()).sort()).toEqual([other, SEED_GROUP].sort());
    });

    it("숨긴 묶음 둘이 새 사진과 한 새 묶음에 모두 들었을 때, 둘 다 함께 바뀌어야 한다", async () => {
      await dismiss(SEED_GROUP);
      const other = await hiddenPair(false);
      await importLater("photo-01");

      const { body } = await upload(
        [...SEED_PHOTOS, "photo-01", "photo-20", "photo-21"],
        [group(...SEED_PHOTOS, "photo-20", "photo-21", "photo-01")],
      );

      expect(body.removed_group_ids.sort()).toEqual([other, SEED_GROUP].sort());
      expect(Object.values(await state()).map((made) => (made as Json).members.length)).toEqual([8]);
      expect(await dismissedIds()).toEqual([]);
    });

    it("숨긴 묶음의 구성원이 휴지통에 있어 새 묶음에 없을 때, 남은 구성원이 모두 들었으면 다시 보여야 한다", async () => {
      await dismiss(SEED_GROUP);
      await trash(["photo-49"]);
      await importLater("photo-01");

      const { body } = await upload(
        ["photo-45", "photo-46", "photo-47", "photo-48", "photo-01"],
        [group("photo-46", "photo-45", "photo-47", "photo-48", "photo-01")],
      );

      expect(body.removed_group_ids).toEqual([SEED_GROUP]);
      expect(Object.values(await state()).map((made) => (made as Json).members)).toEqual([
        ["photo-01", "photo-45", "photo-46*", "photo-47", "photo-48"],
      ]);
      expect(await dismissedIds()).toEqual([]);
    });

    it("늦게 가져온 사진 둘 중 하나만 직접 묶은 묶음에 있을 때, 다른 하나로 다시 보이고 묶인 사진은 넣지 않아야 한다", async () => {
      await dismiss(SEED_GROUP);
      const mine = (await manual(["photo-02", "photo-04"], "photo-02")).body.group_id;
      await importLater("photo-01", "photo-02");

      const { body } = await upload([...SEED_PHOTOS, "photo-01", "photo-02"], [group(...SEED_PHOTOS, "photo-01", "photo-02")]);

      expect(body.removed_group_ids).toEqual([SEED_GROUP]);
      expect(body.skipped_photo_ids).toEqual(["photo-02"]);
      const after = await groupOf();
      expect(after["photo-02"]).toBe(mine);
      expect(after["photo-01"]).toBe(after["photo-45"]);
      expect(after["photo-45"]).not.toBe(SEED_GROUP);
    });

    it("숨긴 묶음이 둘로 갈려 요청 둘에 걸쳤을 때, 앞 요청만 오고 멈춰도 뒤 요청까지 와도 묶음을 숨긴 채 그대로 두어야 한다", async () => {
      await dismiss(SEED_GROUP);
      await importLater("photo-01");
      const before = await state();

      // 폰이 2,000장 경계나 하루 예산에서 멈추면 뒤 요청은 다음 날에 온다.
      expect((await upload(["photo-45", "photo-46"], [group("photo-46", "photo-45")])).body.removed_group_ids).toEqual([]);
      expect(await state()).toEqual(before);
      const { body } = await upload(["photo-47", "photo-48", "photo-49", "photo-01"], [group("photo-47", "photo-48", "photo-49", "photo-01")]);

      expect(body.removed_group_ids).toEqual([]);
      expect(await state()).toEqual(before);
      expect(await dismissedIds()).toEqual([SEED_GROUP]);
    });

    it("다시 보인 뒤 같은 계산을 다시 보냈을 때, 아무것도 바꾸지 않아야 한다", async () => {
      await dismiss(SEED_GROUP);
      await importLater("photo-01");
      const calculation = [group("photo-46", "photo-45", "photo-47", "photo-48", "photo-49", "photo-01")];
      const changeId = crypto.randomUUID();
      await upload([...SEED_PHOTOS, "photo-01"], calculation, changeId);
      const after = await state();
      const kept = await revision();

      // 같은 요청을 다시 보낸 것(같은 change_id)과 폰이 같은 계산을 새로 보낸 것.
      expect((await upload([...SEED_PHOTOS, "photo-01"], calculation, changeId)).status).toBe(200);
      expect(await revision()).toBe(kept);
      expect((await upload([...SEED_PHOTOS, "photo-01"], calculation)).body.removed_group_ids).toEqual([]);
      expect(await state()).toEqual(after);
    });

    it("다른 묶음이 함께 있을 때, 다시 보인 묶음 말고는 사진, 묶음, 인물 기록이 그대로여야 한다", async () => {
      const mine = (await manual(["photo-10", "photo-11"], "photo-10")).body.group_id;
      await upload(["photo-20", "photo-21"], [group("photo-20", "photo-21")]);
      const other = (await groupOf())["photo-20"]!;
      await dismiss(other);
      await dismiss(SEED_GROUP);
      await importLater("photo-01", "photo-12");
      const before = await state();
      const photos = (await server.readAll("/photos")).pages.flat();
      const people = [(await server.readAll("/faces?embedding=0")).pages.flat(), (await server.readAll("/tags")).pages.flat()];

      const { body } = await upload(
        [...SEED_PHOTOS, "photo-01", "photo-10", "photo-11", "photo-12", "photo-20", "photo-21"],
        [group(...SEED_PHOTOS, "photo-01"), group("photo-10", "photo-11", "photo-12"), group("photo-20", "photo-21")],
      );

      expect(body.removed_group_ids).toEqual([SEED_GROUP]);
      const after = await state();
      expect(after[mine]).toEqual(before[mine]);
      expect(after[other]).toEqual(before[other]);
      expect(await dismissedIds()).toEqual([other]);
      expect((await server.readAll("/photos")).pages.flat()).toEqual(photos);
      expect([(await server.readAll("/faces?embedding=0")).pages.flat(), (await server.readAll("/tags")).pages.flat()]).toEqual(people);
    });
  });

  it("휴지통에 있는 사진이 섞였을 때, 그 사진은 넣지 않고 한 장만 남는 묶음은 만들지 않아야 한다", async () => {
    await trash(["photo-02", "photo-04"]);

    const { status, body } = await upload(
      ["photo-01", "photo-02", "photo-03", "photo-04", "photo-05"],
      [group("photo-02", "photo-01", "photo-03"), group("photo-04", "photo-05")],
    );

    expect(status).toBe(200);
    expect(body.skipped_photo_ids).toEqual(["photo-02", "photo-04", "photo-05"]);
    // 남길 사진(photo-02)을 넣지 못해 남은 사진 중 가장 비슷한 것이 대표이자 남길 사진이 된다.
    expect(Object.values(await state())).toEqual([
      { stacked: true, cover_photo_id: "photo-01", origin: "auto", members: ["photo-01*", "photo-03"] },
      expect.objectContaining({ cover_photo_id: "photo-46" }),
    ]);
  });

  it.each([
    ["한 사진이 두 묶음에", ["photo-01", "photo-02", "photo-03"], [group("photo-01", "photo-02"), group("photo-02", "photo-03")]],
    ["계산한 사진에 없는 사진이", ["photo-01"], [group("photo-01", "photo-02")]],
    ["남길 사진이 없는 묶음이", ["photo-01", "photo-02"], [{ members: [member("photo-01"), member("photo-02")] }]],
    ["남길 사진이 둘인 묶음이", ["photo-01", "photo-02"], [{ members: [member("photo-01", 0, true), member("photo-02", 0, true)] }]],
    ["한 장짜리 묶음이", ["photo-01"], [{ members: [member("photo-01", 0, true)] }]],
  ])("%s 들어 있을 때, 아무것도 바꾸지 않고 400이어야 한다", async (_, photoIds, groups) => {
    const before = await state();

    expect((await upload(photoIds, groups)).body.error).toBe("invalid_body");
    expect(await state()).toEqual(before);
  });

  it("없는 사진이 섞였을 때, 아무것도 바꾸지 않고 404로 그 사진을 알려야 한다", async () => {
    const before = await state();

    expect(await upload(["photo-01", "photo-none"], [])).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["photo-none"] },
    });
    expect(await state()).toEqual(before);
  });

  it("올린 기록을 되돌리려 할 때, 404 change_not_found여야 한다", async () => {
    const { body } = await upload(["photo-01", "photo-02"], [group("photo-01", "photo-02")]);

    expect((await undo(body.change_id)).body.error).toBe("change_not_found");
  });
});

describe("POST /similar-groups/manual(직접 묶기)", () => {
  it("다른 묶음의 사진을 골라 묶었을 때, 그 사진은 원래 묶음에서 빠지고 남은 묶음의 대표와 남길 사진을 다시 골라야 한다", async () => {
    const before = await revision();
    // confirmed_count 없이 바로 묶는다(AGENTS.md 0-6의 예외).
    const { status, body } = await manual(["photo-01", "photo-46"], "photo-01");

    expect(status).toBe(200);
    expect(body.similar_groups.find(({ id }: Json) => id === body.group_id)).toEqual({
      id: body.group_id,
      stacked: true,
      cover_photo_id: "photo-01",
      origin: "manual",
    });
    const groups = await state();
    expect(groups[body.group_id].members).toEqual(["photo-01*", "photo-46"]);
    // photo-46이 빠진 시드 묶음은 남은 사진 중 가장 비슷한 photo-47이 대표이자 남길 사진이다.
    expect(groups[SEED_GROUP]).toEqual({
      stacked: true,
      cover_photo_id: "photo-47",
      origin: "auto",
      members: ["photo-45", "photo-47*", "photo-48", "photo-49"],
    });
    expect(await revision()).not.toBe(before);
  });

  it("한 장만 남는 묶음이 생길 때, 그 묶음은 없어지고 응답의 removed_group_ids로 알려야 한다", async () => {
    const pair = (await upload(["photo-01", "photo-02"], [group("photo-01", "photo-02")])).body.similar_groups[0].id;

    const { body } = await manual(["photo-02", "photo-03"], "photo-03");

    expect(body.removed_group_ids).toEqual([pair]);
    expect(await groupOf()).toMatchObject({ "photo-02": body.group_id, "photo-03": body.group_id });
    expect(await groupOf()).not.toHaveProperty("photo-01");
  });

  it("휴지통에 있는 사진이 섞였을 때, 아무것도 바꾸지 않고 409 photo_trashed로 알려야 한다", async () => {
    await trash(["photo-02"]);
    const before = await state();

    expect(await manual(["photo-01", "photo-02"], "photo-01")).toEqual({
      status: 409,
      body: { error: "photo_trashed", photo_ids: ["photo-02"] },
    });
    expect(await state()).toEqual(before);
  });

  it("대표 사진이 고른 사진에 없을 때, 400이어야 한다", async () => {
    expect((await manual(["photo-01", "photo-02"], "photo-03")).body.error).toBe("invalid_body");
  });

  it("직접 묶은 것을 되돌렸을 때, 새 묶음은 없어지고 빠졌던 사진이 원래 묶음에 같은 값으로 돌아와야 한다", async () => {
    const before = await state();
    const { body } = await manual(["photo-01", "photo-46", "photo-47"], "photo-46");

    const undone = await undo(body.change_id);

    expect(undone.status).toBe(200);
    expect(await state()).toEqual(before);
    expect((await manual(["photo-01", "photo-46", "photo-47"], "photo-46", body.change_id)).body.undone).toBe(true);
  });

  it("묶은 뒤 그 묶음이 다시 바뀌었을 때, 되돌리지 않고 409 changed_later로 알려야 한다", async () => {
    const { body } = await manual(["photo-01", "photo-02", "photo-03"], "photo-01");
    await remove(body.group_id, "photo-03");
    const before = await state();

    expect(await undo(body.change_id)).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: ["photo-03"] },
    });
    expect(await state()).toEqual(before);
  });
});

describe("PATCH /similar-groups/:id(풀기와 대표 바꾸기)", () => {
  it("묶음을 풀었을 때, 겹치지 않고 사용자가 손댄 묶음이 되고 되돌리면 처음과 같아야 한다", async () => {
    const before = await state();
    const { status, body } = await edit(SEED_GROUP, { stacked: false });

    expect(status).toBe(200);
    expect(body.similar_groups).toEqual([{ id: SEED_GROUP, stacked: false, cover_photo_id: "photo-46", origin: "manual" }]);

    expect((await undo(body.change_id)).status).toBe(200);
    expect(await state()).toEqual(before);
  });

  it("이미 그 값인 PATCH를 보냈을 때, 자동 묶음이 사용자가 손댄 묶음으로 바뀌지 않아야 한다", async () => {
    const before = await state();

    const { status } = await edit(SEED_GROUP, { stacked: true, cover_photo_id: "photo-46" });

    expect(status).toBe(200);
    expect(await state()).toEqual(before);
    expect(before[SEED_GROUP].origin).toBe("auto");
  });

  it("대표 사진을 바꿨을 때, 대표만 바뀌고 남길 사진은 그대로여야 한다", async () => {
    await edit(SEED_GROUP, { cover_photo_id: "photo-48" });

    expect((await state())[SEED_GROUP]).toEqual({
      stacked: true,
      cover_photo_id: "photo-48",
      origin: "manual",
      members: ["photo-45", "photo-46*", "photo-47", "photo-48", "photo-49"],
    });
  });

  it.each([
    ["다른 묶음의 사진", "photo-01", 409, { error: "not_in_group", photo_ids: ["photo-01"] }],
    ["없는 사진", "photo-none", 409, { error: "not_in_group", photo_ids: ["photo-none"] }],
  ])("대표로 %s을 골랐을 때, 아무것도 바꾸지 않고 알려야 한다", async (_, cover, status, body) => {
    const before = await state();

    expect(await edit(SEED_GROUP, { cover_photo_id: cover })).toEqual({ status, body });
    expect(await state()).toEqual(before);
  });

  it("대표로 휴지통에 있는 구성원을 골랐을 때, 409 photo_trashed여야 한다", async () => {
    await trash(["photo-48"]);

    expect(await edit(SEED_GROUP, { cover_photo_id: "photo-48" })).toEqual({
      status: 409,
      body: { error: "photo_trashed", photo_ids: ["photo-48"] },
    });
  });

  it("없는 묶음일 때, 404 similar_group_not_found여야 한다", async () => {
    expect(await edit("group-none", { stacked: false })).toEqual({
      status: 404,
      body: { error: "similar_group_not_found", group_ids: ["group-none"] },
    });
  });

  it("바꿀 값이 없을 때, 400이어야 한다", async () => {
    expect((await edit(SEED_GROUP, {})).body.error).toBe("invalid_body");
  });

  it("대표 사진을 휴지통에 넣었을 때, 묶음과 대표는 그대로여야 한다", async () => {
    const before = await state();

    await trash(["photo-46"]);

    expect(await state()).toEqual(before);
  });
});

describe("POST /similar-groups/:id/members/remove(한 장 빼기)", () => {
  it("대표 사진을 뺐을 때, 남은 사진에서 대표와 남길 사진을 다시 고르고 되돌리면 처음과 같아야 한다", async () => {
    const before = await state();
    const { status, body } = await remove(SEED_GROUP, "photo-46");

    expect(status).toBe(200);
    expect((await state())[SEED_GROUP]).toEqual({
      stacked: true,
      cover_photo_id: "photo-47",
      origin: "manual",
      members: ["photo-45", "photo-47*", "photo-48", "photo-49"],
    });

    expect((await undo(body.change_id)).status).toBe(200);
    expect(await state()).toEqual(before);
  });

  it("두 장 묶음에서 한 장을 뺐을 때, 묶음이 없어지고 되돌리면 돌아와야 한다", async () => {
    const pair = (await manual(["photo-01", "photo-02"], "photo-01")).body.group_id;
    const before = await state();

    const { body } = await remove(pair, "photo-02");

    expect(body.removed_group_ids).toEqual([pair]);
    expect(await state()).not.toHaveProperty(pair);
    expect((await undo(body.change_id)).status).toBe(200);
    expect(await state()).toEqual(before);
  });

  it("뺀 사진이 다시 계산할 때, 손댄 묶음이라 다시 들어가지 않아야 한다", async () => {
    await remove(SEED_GROUP, "photo-49");

    const { body } = await upload(SEED_PHOTOS, [group(...SEED_PHOTOS)]);

    // photo-49만 넣을 수 있어 한 장짜리 묶음이 되므로 만들지 않는다.
    expect(body.skipped_photo_ids).toEqual(SEED_PHOTOS);
    expect(body.similar_groups).toEqual([]);
    expect((await state())[SEED_GROUP].members).toEqual(["photo-45", "photo-46*", "photo-47", "photo-48"]);
  });

  it("그 묶음에 없는 사진일 때, 409 not_in_group이어야 한다", async () => {
    expect(await remove(SEED_GROUP, "photo-01")).toEqual({ status: 409, body: { error: "not_in_group", photo_ids: ["photo-01"] } });
  });
});

describe("묶음에서 정리하기(남길 한 장을 뺀 나머지만 휴지통)", () => {
  it("폰이 올린 묶음에서 남길 사진을 빼고 지웠을 때, 나머지만 휴지통에 들어가야 한다", async () => {
    const { body } = await upload(["photo-01", "photo-02", "photo-03"], [group("photo-02", "photo-01", "photo-03")]);
    const keep = body.similar_members.find(({ keep }: Json) => keep).photo_id;
    expect(keep).toBe("photo-02");

    const trashed = await server.request("POST", "/photos/trash", {
      photo_ids: ["photo-01", "photo-03"],
      keep_photo_id: keep,
      confirmed_count: 2,
      change_id: crypto.randomUUID(),
    });

    expect([trashed.status, trashed.body.changed_count]).toEqual([200, 2]);
    const inTrash = (await server.readAll("/photos/trash")).pages.flat().map(({ id }) => id);
    expect(inTrash.sort()).toEqual(["photo-01", "photo-03"]);
  });

  it("다른 묶음으로 옮겨 간 사진이 섞였을 때, 아무것도 넣지 않고 409 not_in_group이어야 한다", async () => {
    await upload(["photo-01", "photo-02", "photo-03"], [group("photo-02", "photo-01", "photo-03")]);
    // 앱이 묶음을 받은 뒤 photo-03을 직접 다른 묶음으로 옮겼다.
    await manual(["photo-03", "photo-04"], "photo-04");

    const trashed = await server.request("POST", "/photos/trash", {
      photo_ids: ["photo-01", "photo-03"],
      keep_photo_id: "photo-02",
      confirmed_count: 2,
      change_id: crypto.randomUUID(),
    });

    expect(trashed).toEqual({ status: 409, body: { error: "not_in_group", photo_ids: ["photo-03"] } });
  });
});

describe("휴지통 비우기와 묶음", () => {
  const LONG_AGO = "2026-01-01T00:00:00Z";
  const NOW = Date.parse("2026-12-20T00:00:00Z");

  async function purge(ids: string[]) {
    const { DB, BUCKET } = await server.env();
    for (const id of ids) {
      const photo = (await DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>())!;
      for (const key of [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key]) await BUCKET.put(key, id);
      await DB.prepare("UPDATE photos SET deleted_at = ? WHERE id = ?").bind(LONG_AGO, id).run();
    }
    const result = await purgeTrash(await server.env(), { clock: () => NOW });
    expect(result.purged_photo_ids.sort()).toEqual([...ids].sort());
  }

  it("직접 묶은 대표 사진을 완전히 지웠을 때, 대표를 다시 고르고 직접 묶기를 되돌리려 하면 그 묶음의 사진으로 409 changed_later여야 한다", async () => {
    const { body } = await manual(["photo-01", "photo-02", "photo-46"], "photo-01");

    await purge(["photo-01"]);

    expect((await state())[body.group_id]).toEqual({
      stacked: true,
      cover_photo_id: "photo-02",
      origin: "manual",
      members: ["photo-02", "photo-46"],
    });
    expect(await undo(body.change_id)).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: ["photo-01", "photo-02", "photo-46"] },
    });
  });

  it("한 장 빼기로 뺀 사진을 완전히 지웠을 때, 되돌리려 하면 지운 사진을 다시 넣지 않고 409 changed_later여야 한다", async () => {
    const { body } = await remove(SEED_GROUP, "photo-49");
    const before = await state();

    await purge(["photo-49"]);

    expect(await undo(body.change_id)).toEqual({ status: 409, body: { error: "changed_later", photo_ids: ["photo-49"] } });
    expect(await state()).toEqual(before);
  });

  it("묶음의 사진이 한 장만 남게 지웠을 때, 한 장짜리 묶음이 남는다(지금 휴지통 비우기의 동작)", async () => {
    const pair = (await manual(["photo-01", "photo-02"], "photo-01")).body.group_id;

    await purge(["photo-02"]);

    expect((await state())[pair]).toEqual({ stacked: true, cover_photo_id: "photo-01", origin: "manual", members: ["photo-01*"] });
  });
});
