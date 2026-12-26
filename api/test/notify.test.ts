import { beforeEach, describe, expect, it, vi } from "vitest";
import { countBlogWaiting, lastBackupAt, notify, type Notification, type PushDevice, type PushResult, type PushSender } from "../src/jobs/notify.ts";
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

/** 시험에서만 쓰는 기기 토큰. 16진수 64자이고 기기마다 다르다. */
const tokenOf = (id: string) => id.replace(/[^0-9a-f]/g, "").padEnd(64, "0").slice(0, 64);
const PHONE = "11111111-1111-4111-8111-111111111111";

/** 받을 기기를 DB에 직접 넣는다. 라우트는 앱 세션과 서버의 지금 시각을 써서, 정한 값이 필요한 시험은 이렇게 넣는다. */
const addDevice = (id: string, { backup = true, blog = true, env = "sandbox" } = {}) =>
  sql(
    "INSERT INTO devices (id, apns_token, apns_env, notify_backup, notify_blog_waiting, updated_at) VALUES (?1, ?2, ?3, ?4, ?5, '2026-12-01T00:00:00Z')",
    id,
    tokenOf(id),
    env,
    backup ? 1 : 0,
    blog ? 1 : 0,
  );
const deviceIds = async () => (await (await db()).prepare("SELECT id FROM devices ORDER BY id").all<{ id: string }>()).results.map((row) => row.id);

/**
 * 보낸 알림을 모아 두는 가짜 발송자. 실제로는 아무 데도 보내지 않는다.
 * `answers`에 기기 id마다 답을 정한다. 정하지 않은 기기는 받는다.
 */
function fakeSender({ fail = false, answers = {} }: { fail?: boolean; answers?: Record<string, PushResult | "fail"> } = {}): PushSender & {
  sent: Notification[];
  calls: { device: string; kind: string }[];
} {
  const sent: Notification[] = [];
  const calls: { device: string; kind: string }[] = [];
  return {
    sent,
    calls,
    async send(device: PushDevice, notification) {
      calls.push({ device: device.id, kind: notification.kind });
      const answer = fail ? "fail" : (answers[device.id] ?? "sent");
      if (answer === "fail") throw new Error("push failed");
      if (answer === "sent") sent.push(notification);
      return answer;
    },
  };
}

const run = async (now: number, sender?: PushSender) => notify(await db(), { now, sender });

// 두 알림을 모두 켠 폰 하나. 받을 기기를 보는 시험은 이 줄을 고치거나 기기를 더한다.
beforeEach(() => addDevice(PHONE));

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

/** 맥의 백업이 끝난 기록을 남긴다. 라우트는 서버의 지금 시각을 쓰므로, 정한 시각이 필요한 시험은 DB에 직접 넣는다. */
const backedUpAt = (at: string) => sql("INSERT INTO backup_runs (id, finished_at) VALUES (?1, ?2)", crypto.randomUUID(), at);

describe("알림 보내기", () => {
  const due = OLDEST + 30 * DAY + SECOND;

  // 블로그 대기만 보려고, 이 묶음의 시각에는 백업 알림이 나오지 않게 둔다(due부터 30일 동안).
  beforeEach(() => backedUpAt("2026-12-02T07:20:01Z"));

  it("30일 넘은 사진이 있을 때, 장 수를 담아 보내고 보낸 시각을 남겨야 한다", async () => {
    const sender = fakeSender();

    expect(await run(due, sender)).toEqual({ sent: ["blog_waiting"], held: [], unsent: [], failed: [], removed_devices: [] });
    expect(sender.sent).toEqual([
      { kind: "blog_waiting", title: "블로그 대기 30일 넘음", body: "가져온 지 30일 넘은 사진이 1장 있어요", photo_count: 1 },
    ]);
    expect(await sends()).toEqual([{ kind: "blog_waiting", sent_at: "2026-12-02T07:20:01Z", photo_count: 1 }]);
  });

  it("30일 넘은 사진이 없으면, 보내지도 남기지도 않아야 한다", async () => {
    const sender = fakeSender();

    expect(await run(OLDEST + 30 * DAY, sender)).toEqual({ sent: [], held: [], unsent: [], failed: [], removed_devices: [] });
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
    expect(await run(due, fakeSender({ fail: true }))).toEqual({ sent: [], held: [], unsent: [], failed: ["blog_waiting"], removed_devices: [] });
    expect(await sends()).toEqual([]);

    const sender = fakeSender();
    expect(await run(due + DAY, sender)).toMatchObject({ sent: ["blog_waiting"] });
    expect(sender.sent).toHaveLength(1);
  });

  it("보낼 곳이 없으면, 규칙만 보고 남기지 않아 나중에 보낼 곳이 생겼을 때 바로 보내야 한다", async () => {
    expect(await run(due)).toEqual({ sent: [], held: [], unsent: ["blog_waiting"], failed: [], removed_devices: [] });
    expect(await sends()).toEqual([]);

    const sender = fakeSender();
    expect(await run(due + SECOND, sender)).toMatchObject({ sent: ["blog_waiting"] });
  });
});

describe("받을 기기", () => {
  /** 블로그 대기와 백업 알림이 모두 나오는 시각(백업 기록 없음). */
  const both = OLDEST + 30 * DAY + SECOND;
  const TABLET = "22222222-2222-4222-8222-222222222222";

  it("켠 기기가 없으면, 보내지도 남기지도 않아야 한다", async () => {
    await sql("UPDATE devices SET notify_backup = 0, notify_blog_waiting = 0");
    const sender = fakeSender();

    expect(await run(both, sender)).toEqual({ sent: [], held: [], unsent: ["blog_waiting", "backup_due"], failed: [], removed_devices: [] });
    expect(sender.calls).toEqual([]);
    expect(await sends()).toEqual([]);
  });

  it("기기가 하나도 없으면, 보낼 곳이 없는 것으로 남기지 않아야 한다", async () => {
    await sql("DELETE FROM devices");

    expect(await run(both, fakeSender())).toMatchObject({ sent: [], unsent: ["blog_waiting", "backup_due"] });
    expect(await sends()).toEqual([]);
  });

  it("앱의 백업 알림(notify_backup)은 backup_due, 블로그 대기 알림(notify_blog_waiting)은 blog_waiting만 막아야 한다", async () => {
    await sql("UPDATE devices SET notify_backup = 0 WHERE id = ?1", PHONE);
    await addDevice(TABLET, { blog: false, env: "production" });
    const sender = fakeSender();

    expect(await run(both, sender)).toMatchObject({ sent: ["blog_waiting", "backup_due"], unsent: [] });
    expect(sender.calls).toEqual([
      { device: PHONE, kind: "blog_waiting" },
      { device: TABLET, kind: "backup_due" },
    ]);
  });

  it("켠 기기마다 한 번씩 보내고, 종류마다 한 줄만 남겨야 한다", async () => {
    await addDevice(TABLET);
    const sender = fakeSender();

    expect(await run(both, sender)).toMatchObject({ sent: ["blog_waiting", "backup_due"] });
    expect(sender.calls).toHaveLength(4);
    expect((await sends()).map((row) => row.kind).sort()).toEqual(["backup_due", "blog_waiting"]);
  });

  it("APNs가 더는 받을 수 없다고 하면, 그 기기 줄을 없애고 다음 종류는 그 기기에 보내지 않아야 한다", async () => {
    await addDevice(TABLET);
    const sender = fakeSender({ answers: { [PHONE]: "unregistered" } });

    expect(await run(both, sender)).toEqual({ sent: ["blog_waiting", "backup_due"], held: [], unsent: [], failed: [], removed_devices: [PHONE] });
    expect(sender.calls).toEqual([
      { device: PHONE, kind: "blog_waiting" },
      { device: TABLET, kind: "blog_waiting" },
      { device: TABLET, kind: "backup_due" },
    ]);
    expect(await deviceIds()).toEqual([TABLET]);
  });

  it("받을 수 있는 기기가 남지 않으면, 보내지 않은 것으로 두고 남기지 않아야 한다", async () => {
    expect(await run(both, fakeSender({ answers: { [PHONE]: "unregistered" } }))).toEqual({
      sent: [],
      held: [],
      unsent: ["blog_waiting", "backup_due"],
      failed: [],
      removed_devices: [PHONE],
    });
    expect(await deviceIds()).toEqual([]);
    expect(await sends()).toEqual([]);
  });

  it("보내는 사이에 앱이 같은 id로 새 토큰을 등록했으면, 그 줄은 남겨야 한다", async () => {
    const sender = fakeSender({ answers: { [PHONE]: "unregistered" } });
    const send = sender.send.bind(sender);
    sender.send = async (device, notification) => {
      await sql("UPDATE devices SET apns_token = ?1 WHERE id = ?2", "f".repeat(64), PHONE);
      return send(device, notification);
    };

    expect(await run(both, sender)).toMatchObject({ removed_devices: [PHONE] });
    expect(await deviceIds()).toEqual([PHONE]);
  });

  it("그 밖의 오류면, 기기는 두고 기기 id만 로그에 남겨야 한다", async () => {
    const logged: string[] = [];
    vi.spyOn(console, "error").mockImplementation((line: string) => void logged.push(line));

    expect(await run(both, fakeSender({ fail: true }))).toEqual({ sent: [], held: [], unsent: [], failed: ["blog_waiting", "backup_due"], removed_devices: [] });
    expect(await deviceIds()).toEqual([PHONE]);
    expect(logged).toEqual([`알림 보내기 실패(blog_waiting, 기기 ${PHONE}): push failed`, `알림 보내기 실패(backup_due, 기기 ${PHONE}): push failed`]);
    expect(logged.join("\n")).not.toContain(tokenOf(PHONE));
  });

  it("한 기기라도 받았으면, 다른 기기가 실패해도 보낸 것으로 남겨야 한다", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    await addDevice(TABLET);

    expect(await run(both, fakeSender({ answers: { [PHONE]: "fail" } }))).toMatchObject({ sent: ["blog_waiting", "backup_due"], failed: [] });
    expect(await sends()).toHaveLength(2);
    expect(await deviceIds()).toEqual([PHONE, TABLET]);
  });

  it("일주일 안에 보낸 종류는, 기기에 보내지 않아야 한다", async () => {
    await run(both, fakeSender());
    const sender = fakeSender();

    expect(await run(both + DAY, sender)).toMatchObject({ sent: [], held: ["blog_waiting", "backup_due"] });
    expect(sender.calls).toEqual([]);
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

describe("백업 알림", () => {
  /** 이 뒤 30일 하고도 하루까지는 블로그 대기가 아직 30일이 안 돼서(2026-12-02 07:20 UTC부터) 백업 알림만 나온다. */
  const BACKED_UP = Date.parse("2026-11-01T00:00:00Z");
  const backup = (body: string) => ({ kind: "backup_due", title: "백업할 때예요", body, photo_count: null });

  it("백업 기록이 한 번도 없으면, 바로 보내야 한다", async () => {
    const sender = fakeSender();

    expect(await run(BACKED_UP, sender)).toEqual({ sent: ["backup_due"], held: [], unsent: [], failed: [], removed_devices: [] });
    expect(sender.sent).toEqual([backup("아직 백업한 기록이 없어요")]);
    expect(await sends()).toEqual([{ kind: "backup_due", sent_at: "2026-11-01T00:00:00Z", photo_count: null }]);
  });

  it("마지막 백업 뒤 정확히 30일이면 아직이고, 1초 지나면 보내야 한다", async () => {
    await backedUpAt("2026-11-01T00:00:00Z");
    const sender = fakeSender();

    expect(await run(BACKED_UP + 30 * DAY, sender)).toEqual({ sent: [], held: [], unsent: [], failed: [], removed_devices: [] });
    expect(await run(BACKED_UP + 30 * DAY + SECOND, sender)).toEqual({ sent: ["backup_due"], held: [], unsent: [], failed: [], removed_devices: [] });
    expect(sender.sent).toEqual([backup("마지막 백업 뒤 30일 지났어요")]);
  });

  it("백업이 여러 번이면, 가장 최근 기록부터 세야 한다", async () => {
    await backedUpAt("2026-11-01T00:00:00Z");
    await backedUpAt("2026-09-01T00:00:00Z");
    await backedUpAt("2026-10-01T00:00:00Z");

    expect(await lastBackupAt(await db())).toBe(BACKED_UP);
    expect(await run(BACKED_UP + 30 * DAY)).toEqual({ sent: [], held: [], unsent: [], failed: [], removed_devices: [] });
  });

  it("보낸 지 7일에서 1초 모자라면 쉬고, 정확히 7일이면 다시 보내야 한다", async () => {
    const sender = fakeSender();
    await run(BACKED_UP, sender);

    expect(await run(BACKED_UP + 7 * DAY - SECOND, sender)).toEqual({ sent: [], held: ["backup_due"], unsent: [], failed: [], removed_devices: [] });
    expect(await run(BACKED_UP + 7 * DAY, sender)).toMatchObject({ sent: ["backup_due"], held: [] });
    expect(sender.sent).toHaveLength(2);
  });

  it("알림을 받고 백업하면, 다음 실행부터 보내지 않아야 한다", async () => {
    const sender = fakeSender();
    await run(BACKED_UP, sender);
    await backedUpAt("2026-11-02T00:00:00Z");

    expect(await run(BACKED_UP + 7 * DAY, sender)).toEqual({ sent: [], held: [], unsent: [], failed: [], removed_devices: [] });
    expect(sender.sent).toHaveLength(1);
  });

  it("백업 알림과 블로그 대기 알림은, 일주일 제한을 따로 세야 한다", async () => {
    const blogDue = OLDEST + 30 * DAY + SECOND;
    const sender = fakeSender();
    expect(await run(blogDue - 3 * DAY, sender)).toMatchObject({ sent: ["backup_due"] });

    expect(await run(blogDue, sender)).toEqual({ sent: ["blog_waiting"], held: ["backup_due"], unsent: [], failed: [], removed_devices: [] });
  });
});

/**
 * D1이 세는 쿼리 수를 센다. 준비한 문장을 실행할 때(first, all, run, raw)와 batch 한 번을 각각 하나로 센다.
 * batch에는 감싸기 전의 진짜 문장을 넘긴다.
 */
function countingDb(real: D1Database) {
  let queries = 0;
  const unwrapped = new WeakMap<object, D1PreparedStatement>();
  const wrap = (statement: D1PreparedStatement): D1PreparedStatement => {
    const proxy = new Proxy({} as D1PreparedStatement, {
      get(_, name) {
        if (name === "bind") return (...values: unknown[]) => wrap(statement.bind(...values));
        const value = (statement as any)[name];
        if (["first", "all", "run", "raw"].includes(name as string)) {
          return (...args: unknown[]) => { queries += 1; return value.apply(statement, args); };
        }
        return typeof value === "function" ? value.bind(statement) : value;
      },
    });
    unwrapped.set(proxy, statement);
    return proxy;
  };
  const db = {
    prepare: (text: string) => wrap(real.prepare(text)),
    batch: (statements: D1PreparedStatement[]) => { queries += 1; return real.batch(statements.map((st) => unwrapped.get(st) ?? st)); },
  } as unknown as D1Database;
  return { db, queries: () => queries };
}

describe("D1 쿼리 수", () => {
  it("두 알림을 모두 보내는 날에도, 알림이 쓰는 쿼리는 4개여야 한다", async () => {
    // 정기 실행 한 번에 휴지통 비우기 최대 45개, eraseDayMemos 1개와 함께 50개다. 늘면 README "알림"의 수를 고친다.
    await sql("INSERT INTO notification_sends (id, kind, sent_at, photo_count) VALUES ('old', 'blog_waiting', '2026-11-01T00:00:00Z', 1)");
    const { db: counted, queries } = countingDb(await db());
    const sender = fakeSender();

    expect(await notify(counted, { now: OLDEST + 30 * DAY + SECOND, sender })).toMatchObject({ sent: ["blog_waiting", "backup_due"] });
    expect(queries()).toBe(4);
    expect((await sends()).map((row) => row.kind).sort()).toEqual(["backup_due", "blog_waiting", "blog_waiting"]);
  });

  it("받을 수 없는 기기를 없애는 날에도, 4개여야 한다", async () => {
    await addDevice("22222222-2222-4222-8222-222222222222");
    const { db: counted, queries } = countingDb(await db());

    expect(await notify(counted, { now: OLDEST + 30 * DAY + SECOND, sender: fakeSender({ answers: { [PHONE]: "unregistered" } }) })).toMatchObject({
      sent: ["blog_waiting", "backup_due"],
      removed_devices: [PHONE],
    });
    expect(queries()).toBe(4);
  });
});

describe("POST /backups", () => {
  it("부르면, 서버의 지금 시각을 끝난 시각으로 남기고 그 뒤로는 백업 알림이 나오지 않아야 한다", async () => {
    const before = Math.floor(Date.now() / SECOND) * SECOND;
    const { status, body } = await server.request("POST", "/backups", {});
    const after = Date.now();

    expect(status).toBe(201);
    expect(body.backup_run.finished_at).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/);
    const at = Date.parse(body.backup_run.finished_at);
    expect(at).toBeGreaterThanOrEqual(before);
    expect(at).toBeLessThanOrEqual(after);
    expect(await lastBackupAt(await db())).toBe(at);
    expect(await run(at + 30 * DAY)).not.toMatchObject({ unsent: expect.arrayContaining(["backup_due"]) });
  });

  it("본문에 값을 넣으면, 남기지 않고 400이어야 한다", async () => {
    const { status, body } = await server.request("POST", "/backups", { finished_at: "2030-01-01T00:00:00Z" });

    expect([status, body.error]).toEqual([400, "invalid_body"]);
    expect(await lastBackupAt(await db())).toBeNull();
  });

  it("JSON이 아니면, 남기지 않고 415여야 한다", async () => {
    const response = await server.fetch("/backups", { method: "POST", headers: { "content-type": "text/plain" }, body: "{}" });

    expect(response.status).toBe(415);
    expect(await lastBackupAt(await db())).toBeNull();
  });
});
