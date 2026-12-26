import { describe, expect, it } from "vitest";
import { ApiError, createClient } from "../api/client.ts";
import { withPhotos } from "../library/library.ts";
import { mockLibrary } from "../testing/mockLibrary.ts";
import {
  membersOf,
  type Trashed,
  toggled,
  trashFailure,
  trashRequest,
  trashTargets,
  trashTexts,
  undoFailure,
  undoRequest,
  undoTexts,
} from "./trash.ts";
import { sheetView } from "./trashUi.ts";

/** photo-01(JPEG)과 photo-02(RAW)를 함께 찍은 묶음으로 둔 목데이터. */
const bundled = () =>
  mockLibrary((lists) => {
    for (const photo of lists.photos) if (photo.id === "photo-01" || photo.id === "photo-02") photo.bundle_id = "bundle-a";
  });

type Sent = { url: string; body: unknown };
type Reply = { status?: number; body: unknown } | Error;

/** 요청마다 차례로 줄 응답을 정해 두는 가짜 서버. 받은 주소와 본문을 남긴다. */
function fakeServer(replies: Reply[]) {
  const sent: Sent[] = [];
  const fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
    sent.push({ url: String(input), body: JSON.parse(String(init?.body)) });
    const reply = replies.shift();
    if (reply === undefined) throw new Error("정해 두지 않은 요청");
    if (reply instanceof Error) throw reply;
    return new Response(JSON.stringify(reply.body), { status: reply.status ?? 200 });
  };
  return { client: createClient({ fetch: fetch as typeof globalThis.fetch }), sent };
}

const changed = (library: ReturnType<typeof mockLibrary>, ids: string[], deleted_at: string | null) =>
  ids.flatMap((id) => {
    const photo = library.photoById.get(id);
    return photo === undefined ? [] : [{ ...photo, deleted_at }];
  });

/** 그리드에 보이는 칸. 기본은 그 라이브러리의 사진 전부다. */
const all = (library: ReturnType<typeof mockLibrary>) => new Set(library.photos.map(({ id }) => id));

describe("고르기", () => {
  it("짝이 둘 다 보이면 한 장을 누를 때 함께 고르고, 다시 누르면 함께 푼다", () => {
    const library = bundled();
    const visible = all(library);
    expect(membersOf(library, visible, "photo-01").toSorted()).toEqual(["photo-01", "photo-02"]);

    const on = toggled(library, visible, new Set(), "photo-02");
    expect([...on].toSorted()).toEqual(["photo-01", "photo-02"]);
    expect([...toggled(library, visible, on, "photo-01")]).toEqual([]);
  });

  it("짝의 하나만 골라져 있으면 누를 때 둘 다 고른다", () => {
    const library = bundled();
    expect([...toggled(library, all(library), new Set(["photo-01"]), "photo-01")].toSorted()).toEqual(["photo-01", "photo-02"]);
  });

  it("화면에 없는 짝은 고르지도 보내지도 않는다(메모 검색, 태그로 거른 폴더)", () => {
    const library = bundled();
    const visible = new Set(["photo-01", "photo-04"]);
    expect(membersOf(library, visible, "photo-01")).toEqual(["photo-01"]);
    const picked = toggled(library, visible, new Set(), "photo-01");
    expect([...picked]).toEqual(["photo-01"]);
    expect(trashTargets(library, picked)).toEqual(["photo-01"]);
  });

  it("화면에 없는 칸은 눌러도 고르지 않는다", () => {
    const library = bundled();
    expect([...toggled(library, new Set(["photo-04"]), new Set(), "photo-01")]).toEqual([]);
  });

  it("혼자인 사진과 라이브 포토는 그 한 장만 고른다", () => {
    const library = bundled();
    const visible = all(library);
    // photo-03은 라이브 포토다. 영상은 같은 사진 줄에 있어 따로 고를 것이 없다.
    expect(library.photoById.get("photo-03")?.kind).toBe("live");
    expect([...toggled(library, visible, new Set(), "photo-03")]).toEqual(["photo-03"]);
    expect([...toggled(library, visible, new Set(["photo-03"]), "photo-03")]).toEqual([]);
  });

  it("짝이 휴지통에 가 목록에 없으면 남은 한 장만 고른다", () => {
    const library = withPhotos(
      bundled(),
      bundled().photos.filter((photo) => photo.id !== "photo-02"),
    );
    expect(membersOf(library, all(bundled()), "photo-01")).toEqual(["photo-01"]);
  });

  it("고른 뒤 목록에서 빠진 사진은 보내지 않는다", () => {
    const library = mockLibrary();
    const smaller = withPhotos(
      library,
      library.photos.filter((photo) => photo.id !== "photo-05"),
    );
    expect(trashTargets(smaller, new Set(["photo-04", "photo-05"]))).toEqual(["photo-04"]);
  });
});

describe("장 수 확인", () => {
  it("한 장이어도 장 수를 보여 주고, 설명은 앱과 같은 한 줄이다", () => {
    expect(trashTexts(1)).toEqual({
      title: "휴지통으로 보내기",
      detail: "고른 사진 1장을 휴지통으로 보내요. 30일이 지나면 원본까지 완전히 지워져요",
      confirm: "1장 휴지통으로 보내기",
    });
    expect(trashTexts(3).confirm).toBe("3장 휴지통으로 보내기");
  });
});

describe("휴지통으로 보내기", () => {
  it("확인한 장 수와 change_id를 함께 보내고, 휴지통에 간 사진을 알려 준다", async () => {
    const library = bundled();
    const ids = ["photo-01", "photo-02"];
    const { client, sent } = fakeServer([
      { body: { change_id: "c1", changed_count: 2, photos: changed(library, ids, "2026-12-26T00:00:00Z") } },
    ]);

    const outcome = await trashRequest(client, ids, "c1")();

    expect(sent).toEqual([{ url: "/api/photos/trash", body: { change_id: "c1", photo_ids: ids, confirmed_count: 2 } }]);
    expect(outcome).toEqual({
      ok: true,
      value: { changeId: "c1", count: 2, trashedIds: ids, summary: "사진 2장을 휴지통으로 보냈어요" },
    });
  });

  it("그사이 다른 기기가 이미 버린 사진도 목록에서 빼지만 센 장 수는 서버가 바꾼 것만이다", async () => {
    const library = mockLibrary();
    const { client } = fakeServer([
      { body: { change_id: "c1", changed_count: 1, photos: changed(library, ["photo-04", "photo-05"], "2026-12-26T00:00:00Z") } },
    ]);
    const outcome = await trashRequest(client, ["photo-04", "photo-05"], "c1")();
    expect(outcome.ok && outcome.value).toMatchObject({
      count: 1,
      trashedIds: ["photo-04", "photo-05"],
      summary: "사진 1장을 휴지통으로 보냈어요",
    });
  });

  it("모두 이미 휴지통에 있었으면 되돌릴 것이 없다", async () => {
    const library = mockLibrary();
    const { client } = fakeServer([
      { body: { change_id: null, changed_count: 0, photos: changed(library, ["photo-04"], "2026-12-25T00:00:00Z") } },
    ]);
    const outcome = await trashRequest(client, ["photo-04"], "c1")();
    expect(outcome.ok && outcome.value).toMatchObject({ changeId: null, count: 0, summary: "고른 사진이 모두 이미 휴지통에 있어요" });
  });

  it("답을 받지 못해 다시 보내면 같은 change_id와 같은 본문을 보낸다", async () => {
    const library = mockLibrary();
    const { client, sent } = fakeServer([
      new TypeError("Failed to fetch"),
      { status: 502, body: { error: "api_unavailable" } },
      {
        body: {
          change_id: "c1",
          changed_count: 1,
          replayed: true,
          undone: false,
          photos: changed(library, ["photo-04"], "2026-12-26T00:00:00Z"),
        },
      },
    ]);
    const send = trashRequest(client, ["photo-04"]);

    const first = await send();
    const second = await send();
    const third = await send();

    expect(first).toEqual({
      ok: false,
      failure: { message: "휴지통에 갔는지 확인하지 못했어요. 다시 시도해 주세요", retry: true, reload: true },
    });
    expect(second.ok).toBe(false);
    expect(third.ok).toBe(true);
    expect(new Set(sent.map(({ body }) => JSON.stringify(body))).size).toBe(1);
    expect(sent[0]?.body).toMatchObject({ change_id: expect.stringMatching(/^[0-9a-f-]{36}$/) });
  });
});

describe("휴지통 보내기가 실패했을 때", () => {
  const fail = (status: number, code: string) => trashFailure(new ApiError(status, code, { error: code }));

  it("서버가 막은 것은 다시 보내지 않고 목록을 새로 읽게 한다", () => {
    for (const [status, code] of [
      [404, "photo_not_found"],
      [409, "photo_purging"],
      [409, "confirmation_required"],
      [409, "change_id_reused"],
    ] as const) {
      expect(fail(status, code)).toMatchObject({ retry: false, reload: true });
    }
    expect(fail(404, "photo_not_found").message).toBe("그사이 완전히 지워진 사진이 있어 아무것도 보내지 않았어요. 목록을 새로 읽어 주세요");
  });

  it("세션이 풀렸거나 출처가 다르면 다시 보내지도 새로 읽지도 않는다", () => {
    expect(fail(401, "unauthorized")).toMatchObject({ retry: false, reload: false });
    expect(fail(403, "origin_mismatch")).toEqual({ message: "이 주소에서는 사진을 바꿀 수 없어요", retry: false, reload: false });
  });

  it("400처럼 다시 보내도 같은 거절은 다시 시도를 주지 않고 이유를 보인다", () => {
    expect(fail(400, "invalid_body")).toEqual({
      message: "서버가 받지 않아 아무것도 보내지 않았어요 (400 invalid_body)",
      retry: false,
      reload: false,
    });
  });

  it("쓰기가 겹쳤거나 서버 오류면 같은 요청으로 다시 보낼 수 있다", () => {
    expect(fail(409, "write_conflict")).toMatchObject({ retry: true });
    expect(fail(500, "internal")).toMatchObject({ retry: true, reload: true });
  });
});

describe("확인 시트의 상태", () => {
  const texts = trashTexts(2);

  it("처음에는 장 수가 든 버튼을 누를 수 있다", () => {
    expect(sheetView(texts, { phase: "ready" })).toEqual({
      confirmLabel: "2장 휴지통으로 보내기",
      confirmDisabled: false,
      closeDisabled: false,
      error: null,
      showReload: false,
    });
  });

  it("보내는 동안은 다시 누르거나 닫을 수 없다", () => {
    expect(sheetView(texts, { phase: "sending" })).toMatchObject({ confirmLabel: "보내는 중", confirmDisabled: true, closeDisabled: true });
  });

  it("답을 못 받았으면 이유와 다시 시도, 목록 새로 읽기를 보인다", () => {
    const failure = trashFailure(new TypeError("Failed to fetch"));
    expect(sheetView(texts, { phase: "failed", failure })).toEqual({
      confirmLabel: "다시 시도",
      confirmDisabled: false,
      closeDisabled: false,
      error: "휴지통에 갔는지 확인하지 못했어요. 다시 시도해 주세요",
      showReload: true,
    });
  });

  it("서버가 막았으면 같은 요청을 다시 누를 수 없고 새로 읽기만 남는다", () => {
    const failure = trashFailure(new ApiError(409, "photo_purging", {}));
    expect(sheetView(texts, { phase: "failed", failure })).toMatchObject({
      confirmLabel: "2장 휴지통으로 보내기",
      confirmDisabled: true,
      showReload: true,
    });
  });
});

describe("되돌리기", () => {
  const trashed: Trashed = { changeId: "c1", count: 2, trashedIds: ["photo-01", "photo-02"], summary: "" };
  const names = new Map([
    ["photo-01", "IMG_0001.JPG"],
    ["photo-02", "IMG_0001.DNG"],
  ]);

  it("앱과 같은 글로 묻는다", () => {
    expect(undoTexts(1)).toEqual({ title: "휴지통에서 꺼내기", detail: "사진 1장을 원래 있던 폴더로 되돌려요", confirm: "되돌리기" });
    expect(undoTexts(2)).toEqual({
      title: "휴지통에서 꺼내기",
      detail: "사진 2장을 모두 원래 있던 폴더로 되돌려요",
      confirm: "2장 모두 되돌리기",
    });
  });

  it("두 장 이상이면 장 수를 보내고, 휴지통에서 나온 사진을 목록 모양으로 돌려준다", async () => {
    const library = bundled();
    const { client, sent } = fakeServer([
      { body: { change_id: "c1", changed_count: 2, photos: changed(library, ["photo-01", "photo-02"], null) } },
    ]);

    const outcome = await undoRequest(client, trashed, names)();

    expect(sent).toEqual([{ url: "/api/changes/c1/undo", body: { confirmed_count: 2 } }]);
    const restored = outcome.ok ? outcome.value.restored : [];
    expect(restored.map(({ id }) => id)).toEqual(["photo-01", "photo-02"]);
    expect(restored.some((photo) => "deleted_at" in photo)).toBe(false);
  });

  it("한 장이면 빈 본문을 보낸다", async () => {
    const library = mockLibrary();
    const { client, sent } = fakeServer([{ body: { change_id: "c1", changed_count: 1, photos: changed(library, ["photo-04"], null) } }]);
    await undoRequest(client, { ...trashed, count: 1, trashedIds: ["photo-04"] }, names)();
    expect(sent[0]?.body).toEqual({});
  });

  it("이미 되돌렸으면 성공으로 보고 목록을 다시 받게 한다", async () => {
    const { client } = fakeServer([{ status: 409, body: { error: "already_undone" } }]);
    expect(await undoRequest(client, trashed, names)()).toEqual({ ok: true, value: { restored: [], reload: true } });
  });

  it("그 뒤에 바뀐 사진이 있으면 하나도 되돌리지 않았다고 이름과 함께 알린다", () => {
    const failure = undoFailure(new ApiError(409, "changed_later", { error: "changed_later", photo_ids: ["photo-02", "photo-99"] }), names);
    expect(failure).toEqual({
      message:
        "그 뒤에 휴지통에서 꺼냈거나, 다시 버렸거나, 완전히 지운 사진이 2장 있어 하나도 되돌리지 않았어요. 앱의 휴지통에서 복구해 주세요\nIMG_0001.DNG\n휴지통에 있는 사진",
      retry: false,
      reload: true,
    });
  });

  it("지우는 중이면 되돌릴 수 없고, 답을 못 받았으면 다시 시도할 수 있다", () => {
    expect(undoFailure(new ApiError(409, "photo_purging", {}), names)).toMatchObject({ retry: false });
    expect(undoFailure(new TypeError("Failed to fetch"), names)).toEqual({
      message: "되돌리지 못했어요. 다시 시도해 주세요",
      retry: true,
      reload: false,
    });
  });
});
