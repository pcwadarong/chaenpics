import { LIVE_FOLDER } from "../photo.ts";
import { removeUnregisteredDevices } from "../routes/devices.ts";
import { toUtcSeconds } from "../validate.ts";

const DAY_MS = 24 * 60 * 60 * 1000;
const BLOG_WAITING_MS = 30 * DAY_MS;
const BACKUP_DUE_MS = 30 * DAY_MS;
const RESEND_AFTER_MS = 7 * DAY_MS;

/** 앱의 정리 화면이 블로그 대기로 보는 폴더. 맨 위에 있는 이 이름의 폴더다(ios/Chaenpics/Cleanup/CleanupContents.swift). */
const BLOG_FOLDER_NAME = "블로그 대기";

/** 예약 실행이 규칙을 보고 보내는 알림. 설정 탭에서 종류마다 끌 수 있다. */
export type NotificationKind = "blog_waiting" | "backup_due";

/** "비우기" 요청을 받은 때 바로 보내는 알림. 보안 알림이라 끌 수 없고 등록된 모든 기기에 간다(소유자 결정 2026-12-27). */
export type PurgeRequestedKind = "purge_requested";

/** `photo_count`는 사진을 세는 알림에만 있다. 백업 알림은 비어 있다. */
export type Notification<Kind extends string = NotificationKind | PurgeRequestedKind> = {
  kind: Kind;
  title: string;
  body: string;
  photo_count: number | null;
};

/** 받을 기기. 토큰은 보내는 데만 쓰고 로그에 남기지 않는다. 로그에는 `id`를 쓴다. */
export type PushDevice = { id: string; apns_token: string; apns_env: string };

/** `unregistered`는 APNs가 이 기기는 더 받을 수 없다고 답한 것(410)이다. 그 밖의 실패는 던진다. */
export type PushResult = "sent" | "unregistered";

/** 기기 하나에 알림 하나를 보내는 곳. 애플 푸시로 보내는 구현은 `src/apns.ts`다. */
export type PushSender = { send(device: PushDevice, notification: Notification): Promise<PushResult> };

type DeviceRow = PushDevice & { notify_backup: number; notify_blog_waiting: number };

/** 알림 종류마다 그것을 켜고 끄는 `devices`의 칸. 앱의 설정 이름과 서버의 종류 이름이 달라서(backup과 backup_due) 여기서 잇는다. */
const DEVICE_SWITCH = {
  blog_waiting: "notify_blog_waiting",
  backup_due: "notify_backup",
} as const satisfies Record<NotificationKind, keyof DeviceRow>;

export type NotifyResult = {
  sent: NotificationKind[];
  /** 보낼 때가 됐지만 일주일 안에 이미 보낸 것 */
  held: NotificationKind[];
  /** 보낼 것이 있지만 보낼 곳이 없어 보내지도 남기지도 않은 것 */
  unsent: NotificationKind[];
  /** 보내다 실패해 남기지 않은 것. 다음 실행에서 다시 보낸다. */
  failed: NotificationKind[];
  /** APNs가 더는 받을 수 없다고 답해서 없앤 기기의 id */
  removed_devices: string[];
};

/**
 * 정리 화면의 "블로그 대기"와 같은 사진을 센다. 맨 위의 블로그 대기 폴더와 그 하위 폴더(지운 폴더는 빼고)에 있고, 휴지통에 없고,
 * 가져온 지 30일이 넘었고, 정리 화면에서 다시 추천 안 함을 누르지 않은 사진이다. 정확히 30일이면 아직이다.
 * 폴더로 옮긴 날은 저장하지 않아서 앱처럼 가져온 날(`imported_at`)부터 센다.
 */
export async function countBlogWaiting(db: D1Database, now: number): Promise<number> {
  const row = await db
    .prepare(
      `WITH RECURSIVE blog (id) AS (
         SELECT id FROM folders WHERE parent_id IS NULL AND name = ?1 AND ${LIVE_FOLDER}
         UNION SELECT f.id FROM folders f JOIN blog ON f.parent_id = blog.id WHERE f.${LIVE_FOLDER}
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
function backupNotification(lastAt: number | null, now: number): Notification<NotificationKind> | null {
  if (lastAt === null) return { kind: "backup_due", title: "백업할 때예요", body: "아직 백업한 기록이 없어요", photo_count: null };
  if (now - lastAt <= BACKUP_DUE_MS) return null;
  const days = Math.floor((now - lastAt) / DAY_MS);
  return { kind: "backup_due", title: "백업할 때예요", body: `마지막 백업 뒤 ${days}일 지났어요`, photo_count: null };
}

/** 지금 보낼 알림. 같은 알림을 보냈는지는 여기서 보지 않는다. */
export async function dueNotifications(db: D1Database, now: number): Promise<Notification<NotificationKind>[]> {
  const due: Notification<NotificationKind>[] = [];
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
 * 종류마다 따로 읽지 않고 한 번에 읽고, 받을 기기도 같은 batch로 읽는다. 정기 실행 한 번에 휴지통 비우기가 최대 45개를 쓴다(한도는 무료 플랜 1,000개, api/README.md "알림").
 */
async function readSentAndDevices(db: D1Database, now: number): Promise<{ recent: Set<string>; devices: DeviceRow[] }> {
  const [sent, devices] = await db.batch<any>([
    db.prepare("SELECT kind FROM notification_sends GROUP BY kind HAVING max(sent_at) > ?1").bind(toUtcSeconds(now - RESEND_AFTER_MS)),
    db.prepare("SELECT id, apns_token, apns_env, notify_backup, notify_blog_waiting FROM devices ORDER BY id"),
  ]);
  return {
    recent: new Set((sent!.results as { kind: string }[]).map((row) => row.kind)),
    devices: devices!.results as DeviceRow[],
  };
}

/** 한 종류를 켠 기기에 모두 보낸 결과. 한 기기라도 받았으면 보낸 것으로 친다. */
type Delivery = { delivered: number; failed: number; unregistered: PushDevice[] };

async function deliver(sender: PushSender, devices: PushDevice[], notification: Notification): Promise<Delivery> {
  const delivery: Delivery = { delivered: 0, failed: 0, unregistered: [] };
  for (const device of devices) {
    try {
      if ((await sender.send(device, notification)) === "sent") delivery.delivered += 1;
      else delivery.unregistered.push(device);
    } catch (error) {
      // 에러 객체를 그대로 찍으면 붙어 있는 값(기기 토큰, 키)까지 로그에 남는다. 기기는 id로만 남긴다.
      console.error(`알림 보내기 실패(${notification.kind}, 기기 ${device.id}): ${error instanceof Error ? error.message : "unknown"}`);
      delivery.failed += 1;
    }
  }
  return delivery;
}

/**
 * 알림 규칙을 보고 보낼 것을 보낸다. `now`는 예약 실행이 잡힌 시각이다(`ScheduledController.scheduledTime`).
 *
 * 받을 기기는 `devices` 가운데 그 종류를 켠 기기다. 기기마다 따로 보내고, 한 기기라도 받았으면 보낸 것으로 남긴다.
 * 모든 기기에서 실패하면 남기지 않아서 다음 실행에서 다시 보낸다. 일부만 실패한 기기는 일주일 뒤 다음 알림을 받는다.
 * 남기기는 보낸 것 모두를 batch 하나로 하므로, 실패하면 이번에 보낸 것이 모두 다음 실행에서 한 번 더 갈 수 있다.
 * 반대로 남기고 보내다 실패하면 알림 없이 일주일을 넘긴다. 놓치는 것보다 두 번 받는 쪽이 낫다.
 * 한 종류가 실패해도 다른 종류는 보낸다.
 * 보낼 곳이 없으면(`sender`가 없거나 켠 기기가 없음) 규칙만 보고 남기지 않는다. 보낸 적 없는 알림을 보냈다고 남기면 실제로 보내기 시작한 뒤 일주일을 쉰다.
 * APNs가 더는 받을 수 없다고 답한 기기는 남기는 batch에서 함께 없앤다. 다시 설치한 앱은 로그인한 뒤 새 토큰으로 다시 등록한다.
 */
export async function notify(db: D1Database, { now, sender }: { now: number; sender?: PushSender }): Promise<NotifyResult> {
  const result: NotifyResult = { sent: [], held: [], unsent: [], failed: [], removed_devices: [] };
  const due = await dueNotifications(db, now);
  if (due.length === 0) return result;
  const { recent, devices } = await readSentAndDevices(db, now);
  const delivered: Notification<NotificationKind>[] = [];
  const unregistered = new Map<string, PushDevice>();
  for (const notification of due) {
    if (recent.has(notification.kind)) {
      result.held.push(notification.kind);
      continue;
    }
    const targets = devices.filter((device) => device[DEVICE_SWITCH[notification.kind]] === 1 && !unregistered.has(device.id));
    if (!sender || targets.length === 0) {
      result.unsent.push(notification.kind);
      continue;
    }
    const delivery = await deliver(sender, targets, notification);
    for (const device of delivery.unregistered) unregistered.set(device.id, device);
    if (delivery.delivered > 0) delivered.push(notification);
    else if (delivery.failed > 0) result.failed.push(notification.kind);
    // 켠 기기가 모두 더는 받을 수 없는 기기였으면 보낼 곳이 없던 것과 같다.
    else result.unsent.push(notification.kind);
  }
  // 보낸 것과 없앨 기기를 batch 하나로 남긴다. D1은 batch를 쿼리 하나로 센다.
  const writes: D1PreparedStatement[] = [];
  if (delivered.length > 0) {
    const insert = db.prepare("INSERT INTO notification_sends (id, kind, sent_at, photo_count) VALUES (?1, ?2, ?3, ?4)");
    writes.push(...delivered.map((n) => insert.bind(crypto.randomUUID(), n.kind, toUtcSeconds(now), n.photo_count)));
  }
  if (unregistered.size > 0) writes.push(removeUnregisteredDevices(db, [...unregistered.values()].map((device) => device.apns_token)));
  if (writes.length > 0) await db.batch(writes);
  result.sent.push(...delivered.map((n) => n.kind));
  result.removed_devices.push(...unregistered.keys());
  return result;
}

/**
 * "비우기" 요청을 새로 받았다고 등록된 모든 기기에 알린다. 알림 설정(`notify_*`)은 보지 않는다.
 * 훔친 세션으로 비우기를 요청해도 소유자가 24시간 안에 알고 되살릴 수 있게 하려는 것이라, 끌 수 있으면 뜻이 없다.
 * 일주일에 한 번만 보내는 규칙도 쓰지 않는다. 요청마다 보낸다. 보낸 것은 `notification_sends`에 남기고 받은 기기 수를 준다.
 * 앱 세션을 훔친 사람은 먼저 기기 등록을 없앨 수 있어서(`routes/devices.ts`) 이 알림만으로 막을 수 없다(docs/PLAN.md "휴지통과 영구 삭제").
 */
export async function notifyPurgeRequested(db: D1Database, sender: PushSender, { count, now }: { count: number; now: number }): Promise<number> {
  const { results: devices } = await db.prepare("SELECT id, apns_token, apns_env FROM devices ORDER BY id").all<PushDevice>();
  if (devices.length === 0) return 0;
  const notification: Notification<PurgeRequestedKind> = {
    kind: "purge_requested",
    title: `24시간 뒤 사진 ${count}장을 완전히 지워요`,
    body: "내가 한 게 아니면 휴지통에서 되살려 주세요",
    photo_count: count,
  };
  const delivery = await deliver(sender, devices, notification);
  const writes: D1PreparedStatement[] = [];
  if (delivery.delivered > 0) {
    writes.push(
      db
        .prepare("INSERT INTO notification_sends (id, kind, sent_at, photo_count) VALUES (?1, ?2, ?3, ?4)")
        .bind(crypto.randomUUID(), notification.kind, toUtcSeconds(now), count),
    );
  }
  if (delivery.unregistered.length > 0) writes.push(removeUnregisteredDevices(db, delivery.unregistered.map((device) => device.apns_token)));
  if (writes.length > 0) await db.batch(writes);
  return delivery.delivered;
}
