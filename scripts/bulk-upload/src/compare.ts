/**
 * 컴퓨터의 계획을 서버의 지금 목록과 견준다. 서버에는 읽기만 한다(`server.ts`의 GET 넷).
 *
 *   계획(plan.ts, metadata.ts)  ─┐
 *                               ├─→ 사진마다: 새로 올림 / 이미 있음 / 휴지통에 있음
 *   서버 목록(readSnapshot)     ─┘    폴더마다: 새로 만들 폴더 / 이미 있는 폴더
 *
 * 같은 사진인지는 SHA-256으로만 본다. 서버도 같은 내용을 한 줄만 두고(`photos.sha256` 유니크) 그 값으로 이미 있는지 답한다.
 * 이미 있는 사진은 폴더를 옮기지 않는다. 옮기기는 여러 장에 한꺼번에 하는 일이라 앱에서 장 수를 확인받고 한다(AGENTS.md 0-6).
 */
import type { Meta } from "./metadata.ts";
import type { AppPath, Outcome, Passed, Plan } from "./plan.ts";
import { comparePaths } from "./home.ts";
import { type Client, readAll, ServerError } from "./server.ts";

export type ServerFolder = { id: string; parent_id: string | null; name: string };
export type ServerPhoto = {
  id: string;
  sha256: string;
  folder_id: string;
  bytes: number;
  live_video_key: string | null;
  bundle_id: string | null;
  deleted_at: string | null;
  /** 휴지통 목록에만 있다. 비우기가 맡아 지우는 중이다. */
  purging?: boolean;
};

export type Snapshot = {
  inboxId: string;
  folders: ServerFolder[];
  photos: ServerPhoto[];
  trash: ServerPhoto[];
};

const isString = (value: unknown): value is string => typeof value === "string";

function asFolder(item: unknown): ServerFolder | null {
  const folder = item as Partial<ServerFolder> | null;
  if (!isString(folder?.id) || !isString(folder.name) || !(folder.parent_id === null || isString(folder.parent_id))) return null;
  return { id: folder.id, parent_id: folder.parent_id, name: folder.name };
}

function asPhoto(item: unknown): ServerPhoto | null {
  const photo = item as Partial<ServerPhoto> | null;
  if (!isString(photo?.id) || !isString(photo.sha256) || !isString(photo.folder_id) || typeof photo.bytes !== "number") return null;
  const nullable = (value: unknown) => (isString(value) ? value : null);
  return {
    id: photo.id,
    sha256: photo.sha256,
    folder_id: photo.folder_id,
    bytes: photo.bytes,
    live_video_key: nullable(photo.live_video_key),
    bundle_id: nullable(photo.bundle_id),
    deleted_at: nullable(photo.deleted_at),
    ...(photo.purging === true ? { purging: true } : {}),
  };
}

/** 모양이 다른 항목이 하나라도 있으면 멈춘다. 빼고 견주면 그 사진을 "새로 올림"으로 세게 된다. */
function parseAll<T>(items: unknown[], parse: (item: unknown) => T | null, what: string): T[] {
  return items.map((item) => {
    const parsed = parse(item);
    if (parsed === null) throw new ServerError(`서버의 ${what} 목록에 모양이 다른 항목이 있어요`);
    return parsed;
  });
}

/** 세 목록의 시점이 맞지 않을 때 처음부터 다시 받는 횟수. */
export const SNAPSHOT_ATTEMPTS = 3;

/**
 * 서버의 폴더, 사진, 휴지통을 끝까지 받는다. 하나라도 다 받지 못하면 오류를 던진다.
 * 세 목록의 `revision`이 다르면 받는 사이에 사진이 바뀐 것이라 처음부터 다시 받는다.
 * 사진 목록을 받은 뒤 휴지통을 받기 전에 사진을 복구하면 그 사진은 두 목록 어디에도 없어 "새로 올림"으로 세게 된다.
 */
export async function readSnapshot(client: Client, onProgress?: (what: string, pages: number) => void): Promise<Snapshot> {
  for (let attempt = 1; attempt <= SNAPSHOT_ATTEMPTS; attempt++) {
    const inbox = (await client.request("GET /folders/inbox")) as { id?: unknown } | null;
    if (!isString(inbox?.id)) throw new ServerError("서버가 받은 편지함을 알려 주지 않았어요");
    const folders = await readAll(client, "GET /folders", (n) => onProgress?.("폴더", n));
    const photos = await readAll(client, "GET /photos", (n) => onProgress?.("사진", n));
    const trash = await readAll(client, "GET /photos/trash", (n) => onProgress?.("휴지통", n));
    if (folders.revision !== photos.revision || photos.revision !== trash.revision) continue;
    return {
      inboxId: inbox.id,
      folders: parseAll(folders.items, asFolder, "폴더"),
      photos: parseAll(photos.items, asPhoto, "사진"),
      trash: parseAll(trash.items, asPhoto, "휴지통"),
    };
  }
  throw new ServerError(`목록을 받는 동안 서버의 사진이 계속 바뀌어 ${SNAPSHOT_ATTEMPTS}번 다시 받다가 멈췄어요. 폰에서 정리를 멈추고 다시 실행해 주세요`);
}

type Upload = Extract<Outcome, { status: "upload" }>;

export type Verdict = "new" | "exists" | "trash";

export type Matched = {
  outcome: Upload;
  meta: Meta;
  verdict: Verdict;
  /** 서버에 있는 사진. `new`면 없다. */
  serverPhoto?: ServerPhoto;
  /** 그대로 올리거나 건너뛰면 짝이 갈라지는 자리. 보고에 따로 센다. */
  notes: Note[];
  /** `exists`일 때 서버의 폴더가 계획한 폴더와 같은지. 다르면 폰이나 웹에서 옮긴 것이라 옮기지 않는다. */
  inPlannedFolder?: boolean;
};

export type Note =
  /** 라이브 포토인데 서버에는 영상 없이 있다. 서버가 영상을 받지 않아(409 live_video_not_recorded) 영상은 올리지 않는다. */
  | "live_without_video"
  /** 라이브 포토인데 서버에는 다른 영상과 묶여 있다. */
  | "live_other_video"
  /** 라이브 포토의 영상이 서버에 따로 영상 한 개로 있다. 올리면 같은 영상이 라이브 영상으로도 한 번 더 저장된다. */
  | "live_video_standalone"
  /** RAW 묶음인데 서버에는 묶음 없이(또는 다른 묶음으로) 있다. 서버는 이미 있는 사진의 묶음을 바꾸지 않는다. */
  | "bundle_outside"
  /** 새로 올리는 RAW 묶음의 짝이 서버에 묶음 없이 있다. 올려도 앱에서 한 칸으로 묶이지 않는다. */
  | "bundle_partner_outside"
  /** 새로 올리는 RAW 묶음의 짝이 휴지통에 있다. */
  | "bundle_partner_trash"
  /** 휴지통 비우기가 지우는 중이다. */
  | "purging";

export type FolderMatch = {
  names: AppPath;
  id: string | null;
  files: number;
  /**
   * 새로 만들 폴더인데 같은 위치에 대소문자만 다른 서버 폴더가 있으면 그 이름. 저절로 합치지 않고 알리기만 한다.
   * 서버는 이름을 글자 그대로 가르므로(`folders_sibling_name`) 그대로 두면 두 폴더가 생긴다.
   */
  caseVariant?: string;
};

export type Comparison = {
  plan: Plan;
  snapshot: Snapshot;
  matched: Matched[];
  /** 새로 올리는 사진이 들어갈 폴더와 그 위 폴더. 위에서부터. `id`가 null이면 새로 만든다. 받은 편지함은 넣지 않는다. */
  folders: FolderMatch[];
  /** 이미 있는 사진 가운데 서버의 폴더가 계획과 다른 것. 옮기지 않는다. */
  elsewhere: number;
  /** 새로 올릴 바이트. 라이브 영상을 포함한다. */
  newBytes: number;
  counts: Record<Verdict | Exclude<Outcome["status"], "upload">, number>;
};

/** 서버의 라이브 영상 키. `api/src/storage.ts`의 `liveVideoKey`와 같다. */
export const liveVideoKey = (sha256: string) => `live/${sha256}.mov`;

/** 폴더 이름의 경로로 서버 폴더 id를 찾는다. 이름은 계획에서 서버 규칙으로 맞춰 두어 글자 그대로 견준다. */
function folderIndex(folders: readonly ServerFolder[]) {
  const children = new Map<string, Map<string, ServerFolder>>();
  for (const folder of folders) {
    const parent = folder.parent_id ?? "";
    children.set(parent, (children.get(parent) ?? new Map()).set(folder.name, folder));
  }
  const byId = new Map(folders.map((folder) => [folder.id, folder]));
  return {
    find(names: AppPath): string | null {
      let parent = "";
      for (const name of names) {
        const found = children.get(parent)?.get(name);
        if (found === undefined) return null;
        parent = found.id;
      }
      return parent === "" ? null : parent;
    },
    /** 위 폴더는 다 있고 마지막 이름만 없을 때, 같은 위치에 대소문자만 다른 서버 폴더의 이름. */
    caseVariant(names: AppPath): string | undefined {
      const parent = names.length === 1 ? "" : this.find(names.slice(0, -1));
      if (parent === null) return undefined;
      const last = names.at(-1)!;
      const lower = last.toLowerCase();
      for (const name of children.get(parent)?.keys() ?? []) if (name !== last && name.toLowerCase() === lower) return name;
      return undefined;
    },
    /** 서버 폴더의 이름 경로. 부모를 따라 올라간다. 고리가 있거나 부모가 없으면 `null`. */
    pathOf(id: string): AppPath | null {
      const names: string[] = [];
      const seen = new Set<string>();
      for (let current = byId.get(id); current !== undefined; current = current.parent_id === null ? undefined : byId.get(current.parent_id)) {
        if (seen.has(current.id)) return null;
        seen.add(current.id);
        names.unshift(current.name);
        if (current.parent_id === null) return names;
      }
      return null;
    },
  };
}

export function compare(plan: Plan, snapshot: Snapshot): Comparison {
  const active = new Map(snapshot.photos.map((photo) => [photo.sha256, photo]));
  const trashed = new Map(snapshot.trash.map((photo) => [photo.sha256, photo]));
  const uploads = plan.outcomes.filter((o): o is Upload => o.status === "upload");

  const matched: Matched[] = uploads.map((outcome) => {
    if (outcome.meta === undefined) throw new Error(`사진 정보를 읽지 않은 계획이에요: ${outcome.path}`);
    const meta = outcome.meta;
    const inTrash = trashed.get(outcome.sha256);
    if (inTrash !== undefined) return { outcome, meta, verdict: "trash", serverPhoto: inTrash, notes: inTrash.purging ? ["purging"] : [] };
    const existing = active.get(outcome.sha256);
    const live = meta.fields.live_video;
    if (existing !== undefined) {
      const notes: Note[] = [];
      if (live !== undefined && existing.live_video_key !== liveVideoKey(live.sha256)) {
        notes.push(existing.live_video_key === null ? "live_without_video" : "live_other_video");
      }
      if (meta.fields.bundle_id !== undefined && existing.bundle_id !== meta.fields.bundle_id) notes.push("bundle_outside");
      return { outcome, meta, verdict: "exists", serverPhoto: existing, notes };
    }
    const notes: Note[] = [];
    if (live !== undefined && (active.has(live.sha256) || trashed.has(live.sha256))) notes.push("live_video_standalone");
    return { outcome, meta, verdict: "new", notes };
  });

  // RAW 묶음의 짝끼리. 한쪽만 새로 올라가면 다른 쪽의 상태를 새로 올리는 쪽에 적는다.
  const byPath = new Map(matched.map((m) => [m.outcome.path, m]));
  for (const m of matched) {
    if (m.verdict !== "new" || m.meta.bundle === undefined) continue;
    const partner = byPath.get(m.meta.bundle.partnerPath);
    if (partner === undefined) continue;
    if (partner.verdict === "exists" && partner.notes.includes("bundle_outside")) m.notes.push("bundle_partner_outside");
    if (partner.verdict === "trash") m.notes.push("bundle_partner_trash");
  }

  const index = folderIndex(snapshot.folders);
  const needed = new Map<string, FolderMatch>();
  let newBytes = 0;
  for (const m of matched) {
    if (m.verdict !== "new") continue;
    newBytes += m.outcome.size + (m.meta.fields.live_video?.bytes ?? 0);
    const folder = m.outcome.folder;
    for (let depth = 1; depth <= folder.length; depth++) {
      const names = folder.slice(0, depth);
      const key = JSON.stringify(names);
      let entry = needed.get(key);
      if (entry === undefined) {
        const id = index.find(names);
        const caseVariant = id === null ? index.caseVariant(names) : undefined;
        entry = { names, id, files: 0, ...(caseVariant === undefined ? {} : { caseVariant }) };
      }
      if (depth === folder.length) entry.files++;
      needed.set(key, entry);
    }
  }
  const folders = [...needed.values()].sort((a, b) => comparePaths(a.names, b.names));

  for (const m of matched) {
    if (m.verdict !== "exists") continue;
    const serverFolder = m.serverPhoto!.folder_id;
    const planned = m.outcome.folder;
    m.inPlannedFolder = planned.length === 0 ? serverFolder === snapshot.inboxId : JSON.stringify(index.pathOf(serverFolder)) === JSON.stringify(planned);
  }
  const elsewhere = matched.filter((m) => m.inPlannedFolder === false).length;

  const counts: Comparison["counts"] = { new: 0, exists: 0, trash: 0, live_video: 0, duplicate: 0, rejected: 0, skipped: 0, unfollowed: 0 };
  for (const m of matched) counts[m.verdict]++;
  for (const o of plan.outcomes) if (o.status !== "upload") counts[o.status]++;
  const total = Object.values(counts).reduce((sum, n) => sum + n, 0);
  // 하나라도 어느 칸에도 들지 않았거나 두 번 셌으면 보고가 거짓이 된다. 그럴 때는 보고를 만들지 않는다.
  if (total !== plan.outcomes.length) throw new Error(`합계가 맞지 않아요: 훑은 항목 ${plan.outcomes.length}개, 나눈 합 ${total}개`);

  return { plan, snapshot, matched, folders, elsewhere, newBytes, counts };
}

// ── 보고 ────────────────────────────────────────────────────────────

const GB = 1024 ** 3;
const size = (bytes: number) => (bytes >= GB ? `${(bytes / GB).toFixed(1)}GB` : `${(bytes / 1024 ** 2).toFixed(1)}MB`);
const count = (n: number) => n.toLocaleString("ko-KR");
const folderLabel = (names: readonly string[]) => (names.length === 0 ? "받은 편지함" : names.join(" / "));

/**
 * R2 저장 단가(GB-월)와 무료 저장량. 2026-12-26에 Cloudflare R2 가격 문서로 확인했다.
 * 2027-01-01부터 새로 구독하면 $0.0185다. 지금 계정이 어느 쪽인지는 이 스크립트가 알 수 없어 둘 다 보여 준다.
 */
export const R2_PRICE = { now: 0.015, newSubscription: 0.0185, freeGb: 10 } as const;

export function monthlyCost(totalBytes: number): { gb: number; billableGb: number; now: number; newSubscription: number } {
  const gb = totalBytes / GB;
  const billableGb = Math.max(0, gb - R2_PRICE.freeGb);
  return { gb, billableGb, now: billableGb * R2_PRICE.now, newSubscription: billableGb * R2_PRICE.newSubscription };
}

const NOTE_LABEL: Record<Note, string> = {
  live_without_video: "라이브 포토인데 서버에는 영상 없이 있음 (영상은 올리지 않아요)",
  live_other_video: "라이브 포토인데 서버에는 다른 영상과 묶여 있음 (영상은 올리지 않아요)",
  live_video_standalone: "라이브 영상이 서버에 따로 영상으로 이미 있음 (라이브 영상으로 한 번 더 저장돼요)",
  bundle_outside: "RAW 묶음인데 서버에는 묶음 없이 있음 (앱에서 한 칸으로 묶이지 않아요)",
  bundle_partner_outside: "새로 올리는 RAW 묶음의 짝이 서버에 묶음 없이 있음 (한 칸으로 묶이지 않아요)",
  bundle_partner_trash: "새로 올리는 RAW 묶음의 짝이 휴지통에 있음",
  purging: "휴지통 비우기가 지우는 중",
};

const VERDICT_LABEL: Record<Verdict, string> = { new: "새로 올림", exists: "이미 있음", trash: "휴지통에 있음" };

const KIND_LABEL: Record<Meta["fields"]["kind"], string> = {
  photo: "사진",
  live: "라이브",
  video: "영상",
  screenshot: "스크린샷",
  screen_recording: "화면 기록",
};

function byReason(outcomes: readonly Passed[]): string[] {
  const counts = new Map<string, number>();
  for (const outcome of outcomes) counts.set(outcome.reason, (counts.get(outcome.reason) ?? 0) + 1);
  return [...counts].sort((a, b) => b[1] - a[1]).map(([reason, n]) => `    ${reason} ${count(n)}`);
}

/** 서버 이름 줄. 실행할 때마다 맨 위에 둔다(설계 4.6, staging과 prod를 헷갈리지 않게). */
export function serverLine(kindLabel: string, base: string, snapshot: Pick<Snapshot, "photos" | "trash" | "folders">): string {
  return `서버: ${kindLabel}  ${base}\n지금 서버 사진 ${count(snapshot.photos.length)}장 · 휴지통 ${count(snapshot.trash.length)}장 · 폴더 ${count(snapshot.folders.length)}개`;
}

export function summarizeComparison(c: Comparison, header: string): string {
  const of = (verdict: Verdict) => c.matched.filter((m) => m.verdict === verdict);
  const fresh = of("new");
  const kinds = new Map<string, number>();
  for (const m of fresh) kinds.set(KIND_LABEL[m.meta.fields.kind], (kinds.get(KIND_LABEL[m.meta.fields.kind]) ?? 0) + 1);
  const lives = fresh.filter((m) => m.meta.fields.live_video !== undefined).length;
  const newFolders = c.folders.filter((f) => f.id === null);
  const reused = c.folders.filter((f) => f.id !== null);
  const rejected = c.plan.outcomes.filter((o): o is Extract<Outcome, { status: "rejected" }> => o.status === "rejected");
  const unfollowed = c.plan.outcomes.filter((o) => o.status === "unfollowed");
  const lines = [header, ""];
  if (unfollowed.length > 0) {
    lines.push(`!! 따라가지 않은 링크·클라우드 파일 ${count(unfollowed.length)}개, 사진이 있을 수 있어요. 계획 요약을 봐 주세요`, "");
  }
  lines.push(
    `올릴 것          ${count(fresh.length)}장  ${size(c.newBytes)}   (${[...kinds].map(([k, n]) => `${k} ${count(n)}`).join(" · ") || "없음"}` +
      (lives > 0 ? `, 크기는 라이브 영상 ${count(lives)}개 포함)` : ")"),
    `  받은 편지함에   ${count(fresh.filter((m) => m.outcome.folder.length === 0).length)}장`,
    `새로 만들 폴더    ${count(newFolders.length)}개   이미 있는 폴더 ${count(reused.length)}개에도 넣음`,
  );
  for (const folder of newFolders.slice(0, 20)) lines.push(`    + ${folderLabel(folder.names)} (${count(folder.files)}장)`);
  if (newFolders.length > 20) lines.push(`    … ${count(newFolders.length - 20)}개 더, 폴더 CSV에 다 있어요`);
  const variants = newFolders.filter((f) => f.caseVariant !== undefined);
  if (variants.length > 0) {
    lines.push(`   !! 서버에 대소문자만 다른 폴더가 있어 따로 만들어요 ${count(variants.length)}개. 합치려면 PC 폴더 이름을 서버와 같게 바꾸고 다시 실행해요`);
    for (const folder of variants.slice(0, 20)) {
      lines.push(`      ${folderLabel(folder.names)} ↔ 서버 ${folderLabel([...folder.names.slice(0, -1), folder.caseVariant!])}`);
    }
  }
  lines.push(`이미 서버에 있음  ${count(of("exists").length)}장 (건너뜀, 서버의 폴더 그대로)`);
  if (c.elsewhere > 0) lines.push(`    계획과 다른 폴더에 있음 ${count(c.elsewhere)}장 (옮기지 않아요. 옮기려면 앱에서)`);
  lines.push(`휴지통에 있음     ${count(of("trash").length)}장 (건너뜀. 30일이 지나면 지워져요. 살리려면 앱의 휴지통에서)`);
  const notes = new Map<Note, number>();
  for (const m of c.matched) for (const note of m.notes) notes.set(note, (notes.get(note) ?? 0) + 1);
  for (const [note, n] of notes) lines.push(`   !! ${NOTE_LABEL[note]} ${count(n)}장`);
  lines.push(`같은 사진, 건너뜀  ${count(c.counts.duplicate)}개 (폴더 이름순으로 첫 폴더에만 넣음)`);
  lines.push(`못 올림           ${count(rejected.filter((o) => o.item === "file").length)}개`, ...byReason(rejected.filter((o) => o.item === "file")));
  const rejectedFolders = rejected.filter((o) => o.item === "folder");
  if (rejectedFolders.length > 0) lines.push(`못 올림(폴더째)   폴더 ${count(rejectedFolders.length)}개, 안의 파일은 세지 않음`, ...byReason(rejectedFolders));

  const serverBytes = [...c.snapshot.photos, ...c.snapshot.trash].reduce((sum, photo) => sum + photo.bytes, 0);
  const cost = monthlyCost(serverBytes + c.newBytes);
  lines.push(
    "",
    `예상 저장 비용(추정)  서버 지금 ${size(serverBytes)} + 올릴 것 ${size(c.newBytes)} = ${cost.gb.toFixed(1)}GB`,
    cost.billableGb === 0
      ? `    무료 저장량 ${R2_PRICE.freeGb}GB 안이에요. R2 저장비 없음`
      : `    무료 ${R2_PRICE.freeGb}GB를 넘는 ${cost.billableGb.toFixed(1)}GB에 한 달 약 $${cost.now.toFixed(2)} (2027-01-01 뒤 새 구독이면 $${cost.newSubscription.toFixed(2)})`,
    "    원본만 셌어요. 썸네일과 서버에 이미 있는 라이브 영상은 빠져 있어요",
  );

  const k = c.counts;
  lines.push(
    "",
    `합계: 훑은 항목 ${count(c.plan.outcomes.length)}개 = 새로 올림 ${count(k.new)} + 라이브 영상 ${count(k.live_video)} + 이미 있음 ${count(k.exists)}` +
      ` + 휴지통 ${count(k.trash)} + 같은 사진 ${count(k.duplicate)} + 못 올림 ${count(k.rejected)} + 사진 아님 ${count(k.skipped)}` +
      ` + 따라가지 않음 ${count(k.unfollowed)} (폴더째 건너뛴 것은 폴더 하나를 1개로 셈)`,
    "",
    "아직 아무것도 올리지 않았어요.",
  );
  return lines.join("\n");
}

/** 견주기 결과를 파일마다 한 줄. 계획 CSV(`report.ts`의 `filesCsv`)와 같은 경로로 맞춰 볼 수 있다. */
export function comparisonRows(c: Comparison): (string | number)[][] {
  const rows: (string | number)[][] = [["견주기", "컴퓨터 경로", "갈 폴더", "크기(바이트)", "SHA-256", "서버 사진 id", "주의"]];
  for (const m of c.matched) {
    rows.push([
      VERDICT_LABEL[m.verdict],
      m.outcome.path,
      folderLabel(m.outcome.folder),
      m.outcome.size + (m.verdict === "new" ? (m.meta.fields.live_video?.bytes ?? 0) : 0),
      m.outcome.sha256,
      m.serverPhoto?.id ?? "",
      m.notes.map((note) => NOTE_LABEL[note]).join(" / "),
    ]);
  }
  return rows;
}

export function folderRows(c: Comparison): (string | number)[][] {
  const rows: (string | number)[][] = [["앱 폴더", "서버", "새로 올릴 사진 수(바로 든 것)", "서버 폴더 id", "주의"]];
  for (const folder of c.folders) {
    const note = folder.caseVariant === undefined ? "" : `서버에 대소문자만 다른 "${folder.caseVariant}"가 있음`;
    rows.push([folderLabel(folder.names), folder.id === null ? "새로 만듦" : "이미 있음", folder.files, folder.id ?? "", note]);
  }
  return rows;
}
