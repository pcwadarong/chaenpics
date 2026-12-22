import { describe, expect, it, vi } from "vitest";
import { countBlogWaiting, notify, type Notification, type PushSender } from "../src/jobs/notify.ts";
import { runSteps } from "../src/jobs/runSteps.ts";
import { useServer } from "./server.ts";

const server = useServer();

const SECOND = 1000;
const DAY = 24 * 60 * 60 * SECOND;

/** 시드의 블로그 대기에서 가장 먼저 가져온 사진(photo-26)이 들어온 시각. 그 뒤로는 photo-27이 20분 뒤에 들어왔다. */
const OLDEST = Date.parse("2026-11-02T07:20:00Z");

const db = async () => (await server.env()).DB;
const sql = async (text: string, ...values: unknown[]) =>
  (await db())
    .prepare(text)
    .bind(...values)
    .run();
const count = (now: number) => db().then((d) => countBlogWaiting(d, now));
const sends = async () =>
  (await (await db()).prepare("SELECT kind, sent_at, photo_count FROM notification_sends ORDER BY sent_at").all()).results;

/** 보낸 알림을 모아 두는 가짜 발송자. 실제로는 아무 데도 보내지 않는다. */
function fakeSender({ fail = false } = {}): PushSender & { sent: Notification[] } {
  const sent: Notification[] = [];
  return {
    sent,
    async send(notification) {
      if (fail) throw new Error("push failed");
      sent.push(notification);
    },
  };
}

const run = async (now: number, sender?: PushSender) => notify(await db(), { now, sender });

describe("블로그 대기 30일", () => {
  it("가져온 지 정확히 30일이면 아직이고, 1초 지나면 세야 한다", async () => {
    expect(await count(OLDEST + 30 * DAY)).toBe(0);
    expect(await count(OLDEST + 30 * DAY + SECOND)).toBe(1);
    expect(await count(OLDEST + 30 * DAY + 20 * 60 * SECOND + SECOND)).toBe(2);
  });

  it("하위 폴더의 사진은 세고, 같은 이름이라도 맨 위가 아닌 폴더의 사진은 세지 않아야 한다", async () => {
    const now = OLDEST + 30 * DAY + SECOND;
    await sql("INSERT INTO folders (id, parent_id, name, sort_order, offline_pinned, updated_at) VALUES ('f-sub', 'folder-blog', '맛집', 0, 0, '2026-12-01T00:00:00Z')");
    await sql("INSERT INTO folders (id, parent_id, name, sort_order, offline_pinned, updated_at) VALUES ('f-subsub', 'f-sub', '서울', 0, 0, '2026-12-01T00:00:00Z')");
    await sql("INSERT INTO folders (id, parent_id, name, sort_order, offline_pinned, updated_at) VALUES ('f-fake', 'folder-travel', '블로그 대기', 0, 0, '2026-12-01T00:00:00Z')");
    const moved = await sql("UPDATE photos SET folder_id = 'f-subsub', imported_at = '2026-10-01T00:00:00Z' WHERE id = 'photo-01'");
    const elsewhere = await sql("UPDATE photos SET folder_id = 'f-fake', imported_at = '2026-10-01T00:00:00Z' WHERE id = 'photo-02'");
    expect([moved.meta.changes, elsewhere.meta.changes]).toEqual([1, 1]);

    expect(await count(now)).toBe(2);
  });

  it("휴지통에 있거나 정리 화면에서 다시 추천 안 함을 누른 사진은 세지 않아야 한다", async () => {
    const now = OLDEST + 30 * DAY + 30 * 60 * SECOND;
    expect(await count(now)).toBe(2);

    await sql("UPDATE photos SET deleted_at = '2026-12-01T00:00:00Z' WHERE id = 'photo-26'");
    expect(await count(now)).toBe(1);

    const { status } = await server.request("POST", "/cleanup/dismissed", { kind: "blog_waiting", target_id: "photo-27" });
    expect(status).toBe(200);
    expect(await count(now)).toBe(0);
  });

  it("다른 분류에서 다시 추천 안 함을 누른 사진은 그대로 세야 한다", async () => {
    await server.request("POST", "/cleanup/dismissed", { kind: "screenshot", target_id: "photo-26" });
    expect(await count(OLDEST + 30 * DAY + SECOND)).toBe(1);
  });
});

describe("알림 보내기", () => {
  const due = OLDEST + 30 * DAY + SECOND;

  it("30일 넘은 사진이 있을 때, 장 수를 담아 보내고 보낸 시각을 남겨야 한다", async () => {
    const sender = fakeSender();

    expect(await run(due, sender)).toEqual({ sent: ["blog_waiting"], held: [], unsent: [], failed: [] });
    expect(sender.sent).toEqual([
      { kind: "blog_waiting", title: "블로그 대기 30일 넘음", body: "가져온 지 30일 넘은 사진이 1장 있어요", photo_count: 1 },
    ]);
    expect(await sends()).toEqual([{ kind: "blog_waiting", sent_at: "2026-12-02T07:20:01Z", photo_count: 1 }]);
  });

  it("30일 넘은 사진이 없으면, 보내지도 남기지도 않아야 한다", async () => {
    const sender = fakeSender();

    expect(await run(OLDEST + 30 * DAY, sender)).toEqual({ sent: [], held: [], unsent: [], failed: [] });
    expect(sender.sent).toEqual([]);
    expect(await sends()).toEqual([]);
  });

  it("보낸 지 7일에서 1초 모자라면 쉬고, 정확히 7일이면 다시 보내야 한다", async () => {
    const sender = fakeSender();
    await run(due, sender);

    expect(await run(due + DAY, sender)).toMatchObject({ sent: [], held: ["blog_waiting"] });
    expect(await run(due + 7 * DAY - SECOND, sender)).toMatchObject({ sent: [], held: ["blog_waiting"] });
    expect(sender.sent).toHaveLength(1);

    expect(await run(due + 7 * DAY, sender)).toMatchObject({ sent: ["blog_waiting"], held: [] });
    expect(sender.sent).toHaveLength(2);
    expect((await sends()).map((row) => row.sent_at)).toEqual(["2026-12-02T07:20:01Z", "2026-12-09T07:20:01Z"]);
  });

  it("사이에 사진이 늘어도, 일주일 안에는 다시 보내지 않아야 한다", async () => {
    const sender = fakeSender();
    await run(due, sender);
    await sql("UPDATE photos SET imported_at = '2026-10-01T00:00:00Z' WHERE folder_id = 'folder-blog'");

    expect(await run(due + 3 * DAY, sender)).toMatchObject({ sent: [], held: ["blog_waiting"] });
    expect(sender.sent).toHaveLength(1);
  });

  it("보내다 실패하면, 남기지 않고 다음 실행에서 다시 보내야 한다", async () => {
    expect(await run(due, fakeSender({ fail: true }))).toEqual({ sent: [], held: [], unsent: [], failed: ["blog_waiting"] });
    expect(await sends()).toEqual([]);

    const sender = fakeSender();
    expect(await run(due + DAY, sender)).toMatchObject({ sent: ["blog_waiting"] });
    expect(sender.sent).toHaveLength(1);
  });

  it("보낼 곳이 없으면, 규칙만 보고 남기지 않아 나중에 보낼 곳이 생겼을 때 바로 보내야 한다", async () => {
    expect(await run(due)).toEqual({ sent: [], held: [], unsent: ["blog_waiting"], failed: [] });
    expect(await sends()).toEqual([]);

    const sender = fakeSender();
    expect(await run(due + SECOND, sender)).toMatchObject({ sent: ["blog_waiting"] });
  });
});

describe("예약 작업 묶어 돌리기", () => {
  it("앞의 작업이 실패해도, 뒤의 작업은 돌고 그 실패를 던져야 한다", async () => {
    const ran: string[] = [];
    const error = new Error("purge broke");
    vi.spyOn(console, "error").mockImplementation(() => {});

    await expect(
      runSteps([
        ["a", async () => { ran.push("a"); throw error; }],
        ["b", async () => { ran.push("b"); }],
      ]),
    ).rejects.toBe(error);
    expect(ran).toEqual(["a", "b"]);
  });

  it("둘 다 실패하면, 두 에러를 모두 담아 던지고 둘 다 로그에 남겨야 한다", async () => {
    const logged: string[] = [];
    vi.spyOn(console, "error").mockImplementation((line: string) => void logged.push(line));
    const first = new Error("purge broke");
    const second = new Error("notify broke");

    const thrown = await runSteps([
      ["휴지통 비우기", async () => { throw first; }],
      ["알림", async () => { throw second; }],
    ]).catch((error: unknown) => error);

    expect(thrown).toBeInstanceOf(AggregateError);
    expect((thrown as AggregateError).errors).toEqual([first, second]);
    expect(logged).toEqual(["휴지통 비우기 실패: purge broke", "알림 실패: notify broke"]);
  });

  it("모두 성공하면, 던지지 않아야 한다", async () => {
    await expect(runSteps([["a", async () => {}]])).resolves.toBeUndefined();
  });
});
