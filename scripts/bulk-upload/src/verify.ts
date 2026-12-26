/**
 * 다 올린 뒤 컴퓨터의 파일마다 서버에 있는지 확인한다. 서버에는 읽기만 한다(견주기와 같은 GET 넷, `compare.ts`).
 *
 *   견주기(compare)   ─→ 파일마다 하나의 결과
 *                          서버에 있음: 계획한 폴더 / 다른 폴더 / 같은 사진으로 / 라이브 영상으로 / RAW 묶음이 다름
 *                          서버에 없음: 휴지통 / 서버에 없음 / 올릴 수 없던 파일 / 사진 아님
 *
 * 소유자는 이 결과를 보고 컴퓨터의 원본을 정리할 수 있다. 그래서 "서버에 있음"은 서버 목록에 같은 SHA-256과 같은 크기의 사진이
 * 휴지통 밖에 있을 때만 센다. 라이브 영상은 그 사진에 이 파일의 해시로 만든 영상 키가 붙어 있을 때만 센다.
 * 서버는 키(`live/{sha256}.mov`)를 내용 해시로 정하고, 기록할 때 R2의 영상 크기와 md5를 확인한다(`api/src/routes/photos.ts`).
 * 라이브를 끈 사진은 목록에 영상 키가 없어(`api/src/photo.ts`의 `toPhoto`) 영상은 서버에 없음으로 센다. 30일 뒤 지워지기 때문이다.
 * 확인하지 못한 것(해시가 없는 파일, 크기가 다른 사진)은 모두 "서버에 없음" 쪽에 둔다.
 */
import { type Comparison, liveVideoKey, type Matched, type ServerPhoto } from "./compare.ts";
import { SKIPPED_DIRS } from "./plan.ts";
import { reasonKey } from "./uploadReport.ts";

export type Check =
  | "planned"
  | "moved"
  | "copy"
  | "live"
  | "unbundled"
  | "trash"
  | "missing"
  | "rejected"
  | "unseen"
  | "not_photo"
  | "system";

/** 서버에 원본이 있다고 확인한 결과. 이 밖은 모두 서버에 없거나 확인하지 못한 것이다. */
export const ON_SERVER: ReadonlySet<Check> = new Set<Check>(["planned", "moved", "copy", "live", "unbundled"]);

export type Checked = { path: string; check: Check; reason: string; photoId?: string };

export type Verification = { rows: Checked[]; counts: Record<Check, number> };

const CHECK_LABEL: Record<Check, string> = {
  planned: "계획한 폴더에 있음",
  moved: "다른 폴더에 있음",
  copy: "같은 사진으로 있음",
  live: "라이브 영상으로 있음",
  unbundled: "있지만 RAW 묶음이 다름",
  trash: "휴지통에 있음",
  missing: "서버에 없음",
  rejected: "올릴 수 없던 파일",
  unseen: "안을 보지 않음",
  not_photo: "사진 아님",
  system: "시스템 폴더",
};

const TRASH_REASON = "휴지통에 있어요. 30일이 지나면 지워져요. 살리려면 앱의 휴지통에서";
/** `plan.ts`가 파일도 폴더도 아닌 항목에 적는 이유. */
const NOT_A_FILE = "파일이 아니에요";
const SIZE_DIFFERS = "서버에 같은 해시의 사진이 있지만 크기가 달라 확인하지 못했어요";

export function verify(c: Comparison): Verification {
  const active = new Map(c.snapshot.photos.map((photo) => [photo.sha256, photo]));
  const trashed = new Map(c.snapshot.trash.map((photo) => [photo.sha256, photo]));
  const byPath = new Map<string, Matched>(c.matched.map((m) => [m.outcome.path, m]));
  /**
   * 이 해시의 영상을 라이브 영상으로 붙인 사진. 서버는 영상 키를 내용 해시(`live/{sha256}.mov`)로 정하고 기록할 때
   * R2의 크기와 md5를 확인하므로, 키가 같으면 같은 영상이다. 살아 있는 사진을 먼저 본다.
   */
  const liveCarrier = (sha256: string): { photo: ServerPhoto; trashed: boolean } | undefined => {
    const key = liveVideoKey(sha256);
    const found = c.snapshot.photos.find((p) => p.live_video_key === key);
    if (found !== undefined) return { photo: found, trashed: false };
    const gone = c.snapshot.trash.find((p) => p.live_video_key === key);
    return gone === undefined ? undefined : { photo: gone, trashed: true };
  };

  const rows: Checked[] = c.plan.outcomes.map((o): Checked => {
    const row = (check: Check, reason: string, photoId?: string): Checked => ({ path: o.path, check, reason, ...(photoId === undefined ? {} : { photoId }) });
    switch (o.status) {
      case "upload": {
        const m = byPath.get(o.path)!;
        if (m.verdict === "trash") return row("trash", TRASH_REASON, m.serverPhoto!.id);
        if (m.verdict === "new") {
          // 짝 사진 없이 따로 있는 영상이 폰에서 올린 사진의 라이브 영상으로 이미 있을 수 있다. 사진 줄에는 없고 영상 키로만 보인다.
          const carrier = liveCarrier(o.sha256);
          if (carrier?.trashed === false) return row("live", "다른 사진의 라이브 영상으로 서버에 있어요", carrier.photo.id);
          if (carrier?.trashed === true) return row("trash", `이 영상이 붙은 사진이 ${TRASH_REASON}`, carrier.photo.id);
          return row("missing", "서버에 없어요");
        }
        const photo = m.serverPhoto!;
        // 같은 해시인데 크기가 다르면 같은 파일이라고 믿지 않는다.
        if (photo.bytes !== o.size) return row("missing", SIZE_DIFFERS, photo.id);
        if (m.notes.includes("bundle_outside")) return row("unbundled", "사진은 있어요. 서버에는 RAW 묶음 없이(또는 다른 묶음으로) 있어 앱에서 한 칸으로 묶이지 않아요", photo.id);
        return m.inPlannedFolder ? row("planned", "", photo.id) : row("moved", "폰이나 웹에서 다른 폴더로 옮긴 것으로 봐요", photo.id);
      }
      case "live_video": {
        const m = byPath.get(o.photoPath)!;
        // 사진의 크기가 다르면 그 사진을 믿지 않으므로, 거기 붙은 영상도 세지 않는다.
        const carrier = m.verdict === "exists" && m.serverPhoto!.bytes === m.outcome.size ? m.serverPhoto! : undefined;
        if (carrier !== undefined && carrier.live_video_key === liveVideoKey(o.sha256)) return row("live", "", carrier.id);
        const standalone = active.get(o.sha256);
        if (standalone !== undefined && standalone.bytes === o.size) return row("copy", "같은 영상이 따로 한 장으로 서버에 있어요", standalone.id);
        if (m.verdict === "trash") return row("trash", `사진이 ${TRASH_REASON}`, m.serverPhoto!.id);
        if (trashed.has(o.sha256)) return row("trash", TRASH_REASON, trashed.get(o.sha256)!.id);
        if (m.verdict === "new") return row("missing", "라이브 영상, 사진과 함께 서버에 없어요");
        return row("missing", "사진은 서버에 있지만 이 라이브 영상은 붙어 있지 않아요(영상 없이 올렸거나 다른 영상, 또는 앱에서 라이브를 끔)", m.serverPhoto!.id);
      }
      case "duplicate": {
        const found = active.get(o.sha256);
        if (found !== undefined && found.bytes !== o.size) return row("missing", SIZE_DIFFERS, found.id);
        if (found !== undefined) return row("copy", `같은 사진이 서버에 있어요(${o.keptPath})`, found.id);
        // 라이브 영상의 사본은 사진 줄이 아니라 사진의 영상 키로만 서버에 있다.
        const carrier = liveCarrier(o.sha256);
        if (carrier?.trashed === false) return row("copy", `같은 라이브 영상이 사진에 붙어 서버에 있어요(${o.keptPath})`, carrier.photo.id);
        if (trashed.has(o.sha256)) return row("trash", TRASH_REASON, trashed.get(o.sha256)!.id);
        if (carrier?.trashed === true) return row("trash", `사진이 ${TRASH_REASON}`, carrier.photo.id);
        return row("missing", `같은 사진(${o.keptPath})이 서버에 없어요`);
      }
      case "rejected":
      case "unfollowed":
        return row("rejected", o.item === "folder" ? `폴더째: ${o.reason}` : o.reason);
      case "skipped": {
        // 이름이 정해진 시스템 폴더(휴지통, NAS 썸네일 등)는 사진을 두는 곳이 아니다. 점으로 시작하는 폴더나
        // 파일이 아닌 항목은 안을 보지 않았으니 사진이 있을 수 있다.
        if (o.item === "folder" && SKIPPED_DIRS.has(o.segments.at(-1)!.toLowerCase())) return row("system", o.reason);
        if (o.item === "folder" || o.reason === NOT_A_FILE) return row("unseen", `안을 보지 않았어요: ${o.reason}`);
        return row("not_photo", o.reason);
      }
    }
  });

  const counts = Object.fromEntries(Object.keys(CHECK_LABEL).map((check) => [check, 0])) as Record<Check, number>;
  for (const { check } of rows) counts[check]++;
  const total = Object.values(counts).reduce((sum, n) => sum + n, 0);
  // 하나라도 빠지거나 두 번 세면 "모두 N = ..."가 거짓이 된다. 그럴 때는 보고를 만들지 않는다.
  if (total !== c.plan.outcomes.length || rows.length !== c.plan.outcomes.length) {
    throw new Error(`합계가 맞지 않아요: 훑은 항목 ${c.plan.outcomes.length}개, 나눈 합 ${total}개`);
  }
  return { rows, counts };
}

/** 서버에 없는(또는 확인하지 못한) 파일 수. 사진이 아닌 파일은 뺀다. */
export const notOnServer = (v: Verification) => v.counts.trash + v.counts.missing + v.counts.rejected + v.counts.unseen;

const count = (n: number) => n.toLocaleString("ko-KR");

export function verifySummary(v: Verification, header: string, unfollowed: number): string {
  const k = v.counts;
  const on = [...ON_SERVER].reduce((sum, check) => sum + k[check], 0);
  const grouped = (check: Check) => {
    const groups = new Map<string, number>();
    for (const row of v.rows) if (row.check === check) groups.set(reasonKey(row.reason), (groups.get(reasonKey(row.reason)) ?? 0) + 1);
    return [...groups].sort((a, b) => b[1] - a[1]).map(([reason, n]) => `      ${reason} ${count(n)}`);
  };
  const lines = [header, ""];
  if (unfollowed > 0) lines.push(`!! 따라가지 않은 링크·클라우드 파일 ${count(unfollowed)}개, 안에 사진이 있을 수 있어요. 아래 "올릴 수 없던 파일"에 있어요`, "");
  lines.push(
    `서버에 있음                ${count(on)}개`,
    `  계획한 폴더에            ${count(k.planned)}`,
    `  다른 폴더에              ${count(k.moved)}  (폰이나 웹에서 옮긴 것으로 봐요. 잘못이 아니에요)`,
    `  같은 사진으로            ${count(k.copy)}  (같은 내용의 파일이 다른 경로로 서버에 있어요)`,
    `  라이브 영상으로          ${count(k.live)}  (사진에 붙어 있어요)`,
  );
  if (k.unbundled > 0) lines.push(`  !! RAW 묶음이 다름       ${count(k.unbundled)}  (사진은 있어요. 앱에서 한 칸으로 묶이지 않아요)`);
  lines.push(
    `서버에 없음                ${count(notOnServer(v) + k.not_photo + k.system)}개`,
    `  휴지통에 있음            ${count(k.trash)}  (30일이 지나면 지워져요)`,
    `  서버에 없음              ${count(k.missing)}`,
    ...grouped("missing"),
    `  올릴 수 없던 파일        ${count(k.rejected)}`,
    ...grouped("rejected"),
    `  !! 안을 보지 않은 폴더·항목 ${count(k.unseen)}  (점으로 시작하는 숨김 폴더 등. 안에 사진이 있을 수 있어요)`,
    ...grouped("unseen"),
    `  사진 아님                ${count(k.not_photo)}  (숨김 파일, 편집 정보 같은 옆 파일)`,
    ...grouped("not_photo"),
    `  시스템 폴더              ${count(k.system)}  ($RECYCLE.BIN, System Volume Information, @eaDir, __MACOSX. 사진을 두는 곳이 아니에요)`,
    "",
    `모두 ${count(v.rows.length)} = 계획한 폴더 ${count(k.planned)} + 다른 폴더 ${count(k.moved)} + 같은 사진 ${count(k.copy)} + 라이브 영상 ${count(k.live)}` +
      ` + 묶음 다름 ${count(k.unbundled)} + 휴지통 ${count(k.trash)} + 서버에 없음 ${count(k.missing)} + 올릴 수 없음 ${count(k.rejected)} + 사진 아님 ${count(k.not_photo)}` +
      ` + 안 본 폴더 ${count(k.unseen)} + 시스템 폴더 ${count(k.system)}`,
    "(폴더째 건너뛴 것은 폴더 하나를 1개로 셈)",
    "",
    ...(notOnServer(v) === 0 ? ["올릴 사진은 모두 서버에 있어요."] : []),
    ...(notOnServer(v) - k.unseen > 0 ? [`서버에 없는 사진 ${count(notOnServer(v) - k.unseen)}개가 있어요. "서버에 없음" 목록을 봐 주세요.`] : []),
    ...(k.unseen > 0 ? [`안을 보지 않은 폴더·항목 ${count(k.unseen)}개가 있어요. 안의 사진은 세지 않았어요. "서버에 없음" 목록을 봐 주세요.`] : []),
    "이 확인은 서버에 사진 기록이 있는지만 봐요. 컴퓨터 원본을 지워도 된다는 뜻이 아니에요.",
    "원본을 정리하기 전에 할 일은 docs/BULK_UPLOAD.md \"다 올린 뒤\"에 있어요.",
  );
  return lines.join("\n");
}

const HEADER = ["확인", "컴퓨터 경로", "이유", "서버 사진 id"];

/** 파일마다 한 줄. 계획 CSV, 견주기 CSV와 같은 경로로 맞춰 볼 수 있다. */
export function verifyRows(v: Verification): (string | number)[][] {
  return [HEADER, ...v.rows.map((row) => [CHECK_LABEL[row.check], row.path, row.reason, row.photoId ?? ""])];
}

/** 서버에 없는 파일만. 사진이 아닌 옆 파일도 서버에 없으니 넣는다. */
export function missingRows(v: Verification): (string | number)[][] {
  return [HEADER, ...v.rows.filter((row) => !ON_SERVER.has(row.check)).map((row) => [CHECK_LABEL[row.check], row.path, row.reason, row.photoId ?? ""])];
}
