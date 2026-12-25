import { toUtcSeconds } from "../validate.ts";

const DAY_MS = 24 * 60 * 60 * 1000;
const BLOG_WAITING_MS = 30 * DAY_MS;
const BACKUP_DUE_MS = 30 * DAY_MS;
const RESEND_AFTER_MS = 7 * DAY_MS;

/** 앱의 정리 화면이 블로그 대기로 보는 폴더. 맨 위에 있는 이 이름의 폴더다(ios/Chaenpics/Cleanup/CleanupContents.swift). */
const BLOG_FOLDER_NAME = "블로그 대기";

export type NotificationKind = "blog_waiting" | "backup_due";

/** `photo_count`는 사진을 세는 알림에만 있다. 백업 알림은 비어 있다. */
export type Notification = { kind: NotificationKind; title: string; body: string; photo_count: number | null };

/** 폰으로 알림을 보내는 곳. 애플 푸시로 보내는 구현은 푸시 키가 생긴 뒤에 붙인다(#20 조각 5). 받을 기기와 종류별로 켠 값은 `devices`에 있다(routes/devices.ts). */
export type PushSender = { send(notification: Notification): Promise<void> };

export type NotifyResult = {
  sent: NotificationKind[];
  /** 보낼 때가 됐지만 일주일 안에 이미 보낸 것 */
  held: NotificationKind[];
  /** 보낼 것이 있지만 보낼 곳이 없어 보내지도 남기지도 않은 것 */
  unsent: NotificationKind[];
  /** 보내다 실패해 남기지 않은 것. 다음 실행에서 다시 보낸다. */
  failed: NotificationKind[];
};

/**
 * 정리 화면의 "블로그 대기"와 같은 사진을 센다. 맨 위의 블로그 대기 폴더와 그 하위 폴더에 있고, 휴지통에 없고,
 * 가져온 지 30일이 넘었고, 정리 화면에서 다시 추천 안 함을 누르지 않은 사진이다. 정확히 30일이면 아직이다.
 * 폴더로 옮긴 날은 저장하지 않아서 앱처럼 가져온 날(`imported_at`)부터 센다.
 */
export async function countBlogWaiting(db: D1Database, now: number): Promise<number> {
  const row = await db
    .prepare(
      `WITH RECURSIVE blog (id) AS (
         SELECT id FROM folders WHERE parent_id IS NULL AND name = ?1
         UNION SELECT f.id FROM folders f JOIN blog ON f.parent_id = blog.id
       )
       SELECT count(*) AS n FROM photos p
       WHERE p.folder_id IN (SELECT id FROM blog) AND p.deleted_at IS NULL AND p.imported_at < ?2
         AND NOT EXISTS (SELECT 1 FROM dismissed_suggestions d WHERE d.kind = 'blog_waiting' AND d.target_id = p.id)`,
    )
    .bind(BLOG_FOLDER_NAME, toUtcSeconds(now - BLOG_WAITING_MS))
    .first<number>("n");
  return row ?? 0;
}

/** 맥의 백업이 마지막으로 끝난 시각(UTC 밀리초). 한 번도 없으면 null이다. */
export async function lastBackupAt(db: D1Database): Promise<number | null> {
  const finishedAt = await db.prepare("SELECT max(finished_at) AS at FROM backup_runs").first<string | null>("at");
  return finishedAt == null ? null : Date.parse(finishedAt);
}

/**
 * 백업 알림. 마지막 백업 뒤 30일이 넘었거나 백업한 적이 한 번도 없으면 보낸다. 정확히 30일이면 아직이다.
 * 기록이 없을 때 바로 보내는 건, 서버에 기록을 남기기 전의 백업은 서버가 알 수 없어서 백업이 없는 것과 구별하지 못하기 때문이다.
 * 놓치는 것보다 한 번 더 백업하는 쪽이 낫다.
 */
function backupNotification(lastAt: number | null, now: number): Notification | null {
  if (lastAt === null) return { kind: "backup_due", title: "백업할 때예요", body: "아직 백업한 기록이 없어요", photo_count: null };
  if (now - lastAt <= BACKUP_DUE_MS) return null;
  const days = Math.floor((now - lastAt) / DAY_MS);
  return { kind: "backup_due", title: "백업할 때예요", body: `마지막 백업 뒤 ${days}일 지났어요`, photo_count: null };
}

/** 지금 보낼 알림. 같은 알림을 보냈는지는 여기서 보지 않는다. */
export async function dueNotifications(db: D1Database, now: number): Promise<Notification[]> {
  const due: Notification[] = [];
  const blogWaiting = await countBlogWaiting(db, now);
  if (blogWaiting > 0) {
    due.push({ kind: "blog_waiting", title: "블로그 대기 30일 넘음", body: `가져온 지 30일 넘은 사진이 ${blogWaiting}장 있어요`, photo_count: blogWaiting });
  }
  const backup = backupNotification(await lastBackupAt(db), now);
  if (backup) due.push(backup);
  return due;
}

/**
 * 일주일 안에 보낸 종류. 정확히 7일이면 다시 보낸다. 예약 실행은 매번 같은 시각에 잡혀서, 7일 전에 보냈으면 오늘 보내야 한다.
 * 종류마다 따로 읽지 않고 한 번에 읽는다. 정기 실행 한 번의 D1 쿼리 한도(무료 플랜 50개)에 휴지통 비우기가 이미 44개를 쓴다.
 */
async function sentWithinWeek(db: D1Database, now: number): Promise<Set<string>> {
  const { results } = await db
    .prepare("SELECT kind FROM notification_sends GROUP BY kind HAVING max(sent_at) > ?1")
    .bind(toUtcSeconds(now - RESEND_AFTER_MS))
    .all<{ kind: string }>();
  return new Set(results.map((row) => row.kind));
}

/**
 * 알림 규칙을 보고 보낼 것을 보낸다. `now`는 예약 실행이 잡힌 시각이다(`ScheduledController.scheduledTime`).
 *
 * 보낸 뒤에 남긴다. 보내기가 실패하면 남기지 않아서 다음 실행에서 다시 보낸다. 남기기는 보낸 것 모두를 batch 하나로 하므로, 실패하면 이번에 보낸 것이 모두 다음 실행에서 한 번 더 갈 수 있다.
 * 반대로 남기고 보내다 실패하면 알림 없이 일주일을 넘긴다. 놓치는 것보다 두 번 받는 쪽이 낫다.
 * 한 종류가 실패해도 다른 종류는 보낸다.
 * 보낼 곳이 없으면(`sender` 없음) 규칙만 보고 남기지 않는다. 보낸 적 없는 알림을 보냈다고 남기면 실제로 보내기 시작한 뒤 일주일을 쉰다.
 */
export async function notify(db: D1Database, { now, sender }: { now: number; sender?: PushSender }): Promise<NotifyResult> {
  const result: NotifyResult = { sent: [], held: [], unsent: [], failed: [] };
  const due = await dueNotifications(db, now);
  const recent = due.length > 0 ? await sentWithinWeek(db, now) : new Set<string>();
  const delivered: Notification[] = [];
  for (const notification of due) {
    if (recent.has(notification.kind)) {
      result.held.push(notification.kind);
      continue;
    }
    if (!sender) {
      result.unsent.push(notification.kind);
      continue;
    }
    try {
      await sender.send(notification);
    } catch (error) {
      // 에러 객체를 그대로 찍으면 붙어 있는 값(기기 토큰, 키)까지 로그에 남는다.
      console.error(`알림 보내기 실패(${notification.kind}): ${error instanceof Error ? error.message : "unknown"}`);
      result.failed.push(notification.kind);
      continue;
    }
    delivered.push(notification);
  }
  // 보낸 것을 batch 하나로 남긴다. D1은 batch를 쿼리 하나로 센다.
  if (delivered.length > 0) {
    const insert = db.prepare("INSERT INTO notification_sends (id, kind, sent_at, photo_count) VALUES (?1, ?2, ?3, ?4)");
    await db.batch(delivered.map((n) => insert.bind(crypto.randomUUID(), n.kind, toUtcSeconds(now), n.photo_count)));
    result.sent.push(...delivered.map((n) => n.kind));
  }
  return result;
}
