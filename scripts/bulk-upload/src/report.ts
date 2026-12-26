/**
 * 계획을 사람이 읽는 요약과 CSV로 남긴다. 이 스크립트에서 파일을 쓰는 곳은 여기 하나이고,
 * 보고서 폴더가 고른 맨 위 폴더 안이면 쓰지 않는다(원본 폴더에는 아무것도 쓰지 않는다, AGENTS.md 0-4).
 */
import { mkdir, writeFile } from "node:fs/promises";
import { isInside, type PathApi } from "./paths.ts";
import type { Meta } from "./metadata.ts";
import type { Outcome, Passed, Plan } from "./plan.ts";
import { realPathOf } from "./source.ts";

const STATUS_LABEL: Record<Outcome["status"], string> = {
  upload: "올림",
  live_video: "라이브 영상(사진에 붙음)",
  duplicate: "같은 사진, 건너뜀",
  rejected: "못 올림",
  skipped: "사진 아님, 건너뜀",
  unfollowed: "따라가지 않음",
};

const TAKEN_LABEL: Record<Meta["takenAtSource"], string> = {
  exif: "EXIF",
  quicktime: "QuickTime(시차 포함)",
  quicktime_utc: "QuickTime(UTC)",
  quicktime_camera: "카메라 영상 QuickTime(UTC로 봄)",
  quicktime_wall: "카메라 영상 QuickTime(파일 이름과 같아 현지 시각으로 봄)",
  takeout: "테이크아웃 JSON",
  file_name: "파일 이름",
  modified: "파일 수정 시각",
};
const TZ_LABEL: Record<Meta["tzSource"], string> = { date: "날짜에 붙은 시차", file: "파일의 시차 칸", gps: "GPS 자리", pc: "이 PC 시간대" };
const KIND_LABEL: Record<Meta["fields"]["kind"], string> = {
  photo: "사진",
  live: "라이브",
  video: "영상",
  screenshot: "스크린샷",
  screen_recording: "화면 기록",
};

const folderLabel = (names: readonly string[]) => (names.length === 0 ? "받은 편지함" : names.join(" / "));

const GB = 1024 ** 3;
const size = (bytes: number) => (bytes >= GB ? `${(bytes / GB).toFixed(1)}GB` : `${(bytes / 1024 ** 2).toFixed(1)}MB`);
const count = (n: number) => n.toLocaleString("ko-KR");

/** 이유별로 센 줄. 많은 것부터. */
function byReason(outcomes: readonly Passed[]): string[] {
  const counts = new Map<string, number>();
  for (const outcome of outcomes) counts.set(outcome.reason, (counts.get(outcome.reason) ?? 0) + 1);
  return [...counts].sort((a, b) => b[1] - a[1]).map(([reason, n]) => `    ${reason} ${count(n)}`);
}

/** 파일과 폴더째 건너뛴 것을 나눠 센 줄. 폴더째면 안에 사진이 몇 장 있었는지 모른다. */
function passedLines(label: string, outcomes: readonly Passed[]): string[] {
  const files = outcomes.filter((o) => o.item === "file");
  const folders = outcomes.filter((o) => o.item === "folder");
  const lines = [`${label} ${count(files.length)}개`, ...byReason(files)];
  if (folders.length > 0) lines.push(`${label}(폴더째) 폴더 ${count(folders.length)}개, 안의 파일은 세지 않음`, ...byReason(folders));
  return lines;
}

export function summarize(plan: Plan): string {
  const of = <S extends Outcome["status"]>(status: S) => plan.outcomes.filter((o): o is Extract<Outcome, { status: S }> => o.status === status);
  const uploads = of("upload");
  const duplicates = of("duplicate");
  const rejected = of("rejected");
  const skipped = of("skipped");
  const unfollowed = of("unfollowed");
  const liveVideos = of("live_video");
  const photos = uploads.filter((o) => o.format.kind === "photo").length;
  const merged = plan.folders.filter((folder) => folder.sources.length > 1);
  const depth = Math.max(0, ...plan.folders.map((folder) => folder.names.length));
  const lines = [`고른 폴더: ${plan.root}`, ""];
  // 사진이 통째로 빠질 수 있는 자리라 맨 위에 크게 둔다. 윈도우는 OneDrive 클라우드 파일도 링크처럼 보인다.
  if (unfollowed.length > 0) {
    const cloud = unfollowed.filter((o) => o.target === null).length;
    lines.push(
      `!! 따라가지 않음 ${count(unfollowed.length)}개, 사진이 있을 수 있어요`,
      `    클라우드 파일이나 특수 항목(OneDrive 같은 곳) ${count(cloud)}`,
      `    링크 ${count(unfollowed.length - cloud)}`,
      "   할 일: OneDrive 같은 클라우드 폴더면 PC에 내려받은 일반 폴더로 옮긴 뒤 그 폴더를 다시 고르세요.",
      "          링크는 가리키는 폴더를 따로 골라 계획을 만드세요. 목록은 파일 CSV의 \"따라가지 않음\" 줄이에요.",
      "",
    );
  }
  lines.push(
    // 라이브 영상도 같이 올라가니 크기에 넣는다. 개수는 사진에 붙어 한 장이라 넣지 않는다.
    `올릴 것        ${count(uploads.length)}개  ${size([...uploads, ...liveVideos].reduce((sum, o) => sum + o.size, 0))}   (사진 ${count(photos)} · 영상 ${count(uploads.length - photos)}` +
      (liveVideos.length > 0 ? `, 크기는 라이브 영상 ${count(liveVideos.length)}개 포함)` : ")"),
    `받은 편지함     ${count(uploads.filter((o) => o.folder.length === 0).length)}개`,
    `만들 폴더       ${count(plan.folders.length)}개   가장 깊은 곳 ${depth}단계`,
  );
  if (plan.metadata !== undefined) lines.push(...metadataLines(plan, uploads.flatMap((o) => (o.meta === undefined ? [] : [o.meta]))));
  if (merged.length > 0) lines.push(`이름이 같아져 합친 폴더 ${count(merged.length)}개 (자모가 풀린 이름이나 앞뒤 공백)`);
  if (plan.inboxSources.length > 1) lines.push(`받은 편지함으로 합친 폴더 ${count(plan.inboxSources.length)}곳 (맨 위 폴더와 "받은 편지함" 폴더)`);
  lines.push(`같은 사진, 건너뜀 ${count(duplicates.length)}개 (폴더 이름순으로 첫 폴더에만 넣음)`);
  lines.push(...passedLines("못 올림", rejected), ...passedLines("사진 아님, 건너뜀", skipped));
  const total = plan.outcomes.length;
  lines.push(
    "",
    `합계: 훑은 항목 ${count(total)}개 = 올림 ${count(uploads.length)}` +
      (plan.metadata === undefined ? "" : ` + 라이브 영상 ${count(liveVideos.length)}`) +
      ` + 같은 사진 ${count(duplicates.length)} + 못 올림 ${count(rejected.length)}` +
      ` + 사진 아님 ${count(skipped.length)} + 따라가지 않음 ${count(unfollowed.length)} (폴더째 건너뛴 것은 폴더 하나를 1개로 셈)`,
  );
  return lines.join("\n");
}

/** 셀 수 있는 것을 "이름 수 · 이름 수"로. 0인 것은 뺀다. */
function tally<K extends string>(labels: Record<K, string>, keys: readonly K[]): string {
  const counts = new Map<K, number>();
  for (const key of keys) counts.set(key, (counts.get(key) ?? 0) + 1);
  return (Object.keys(labels) as K[])
    .filter((key) => counts.has(key))
    .map((key) => `${labels[key]} ${count(counts.get(key)!)}`)
    .join(" · ");
}

/** 사진 정보를 읽은 뒤의 줄. 서버에 기록할 장 수, 짝, 날짜와 위치를 어디서 정했는지. */
function metadataLines(plan: Plan, metas: readonly Meta[]): string[] {
  const summary = plan.metadata!;
  const bundles = metas.filter((m) => m.bundle?.role === "raw").length;
  const guessed = metas.filter((m) => m.takenAtSource === "file_name" || m.takenAtSource === "modified").length;
  const lives = metas.filter((m) => m.livePath !== undefined).length;
  const lines = [`  서버에 기록할 사진 ${count(metas.length)}장 = ${tally(KIND_LABEL, metas.map((m) => m.fields.kind)) || "0"}`];
  if (lives > 0) lines.push(`  라이브 포토 ${count(lives)}장은 영상 파일이 함께 가고 한 장으로 셈 (영상은 "라이브 영상"으로 따로 셈)`);
  if (bundles > 0) lines.push(`  RAW 묶음 ${count(bundles)}쌍은 RAW와 JPEG를 두 장으로 셈 (앱에서 한 칸으로 보임)`);
  lines.push("", `찍은 때   ${tally(TAKEN_LABEL, metas.map((m) => m.takenAtSource)) || "없음"}`);
  if (guessed > 0) lines.push(`   !! 파일 이름이나 수정 시각에서 정한 ${count(guessed)}장은 틀릴 수 있어요. 목록은 파일 CSV의 "찍은 때 출처" 칸, 앱의 날짜 바꾸기로 고쳐요`);
  if (summary.cameraVideos.length > 0) {
    lines.push(`   !! 카메라 영상, 시각이 몇 시간 틀릴 수 있어요 ${count(summary.cameraVideos.length)}개. 목록은 파일 CSV의 "찍은 때 출처" 칸이에요`);
  }
  lines.push(`시차      ${tally(TZ_LABEL, metas.map((m) => m.tzSource)) || "없음"}`);
  const located = metas.filter((m) => m.locationSource !== null);
  lines.push(
    `위치      파일 ${count(located.filter((m) => m.locationSource === "file").length)} · 테이크아웃 JSON ${count(located.filter((m) => m.locationSource === "takeout").length)} · 없음 ${count(metas.length - located.length)}`,
  );
  if (summary.takeoutFiles > 0 || summary.takeoutUnclear.length > 0) {
    lines.push(`테이크아웃 JSON ${count(summary.takeoutFiles)}개, 같은 title이 여럿이라 쓰지 않은 사진 ${count(summary.takeoutUnclear.length)}장`);
  }
  const pairs: [string, readonly string[]][] = [
    ["이름만 같은 사진+영상 (라이브로 묶지 않고 따로 올림)", summary.liveNameOnly],
    ["라이브 짝이 분명하지 않음 (같은 표지가 여럿, 따로 올림)", summary.liveUnclear],
    ["이름만 같은 RAW (날짜나 기종이 달라 따로 올림)", summary.rawNameOnly],
    ["RAW 짝이 분명하지 않음 (같은 이름이 여럿, 따로 올림)", summary.rawUnclear],
    ["RAW와 JPEG가 다른 사진 (JPEG가 잘렸거나 편집본, 따로 올림)", summary.rawEdited],
    ["짝 파일을 못 읽어 함께 미룸 (못 올림에도 있음)", summary.pairBlocked],
    ["확장자를 형식에 맞게 바꿔 올림 (파일 CSV의 \"올릴 이름\" 칸)", summary.renamed],
  ];
  for (const [label, paths] of pairs) if (paths.length > 0) lines.push(`${label} ${count(paths.length)}개`);
  lines.push("");
  return lines;
}

/**
 * 엑셀이 칸의 글을 수식으로 읽지 않게 막는다. `=`, `+`, `-`, `@`로 시작하는 파일 이름이 있을 수 있다.
 * 따옴표 하나를 앞에 붙이면 엑셀은 글자로 보여 주고 따옴표는 보이지 않는다.
 */
function cell(value: string | number): string {
  let text = String(value);
  if (/^[=+\-@\t\r]/.test(text)) text = `'${text}`;
  return /[",\r\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
}

/** UTF-8 BOM을 붙인다. 없으면 엑셀이 한글을 깨뜨린다. */
export const csv = (rows: (string | number)[][]) => `\uFEFF${rows.map((row) => row.map(cell).join(",")).join("\r\n")}\r\n`;

export function filesCsv(plan: Plan): string {
  const rows: (string | number)[][] = [
    ["결과", "컴퓨터 경로", "앱 폴더", "형식", "크기(바이트)", "SHA-256", "이유", "종류", "찍은 때(UTC)", "시차(분)", "찍은 때 출처", "시차 출처", "위치 출처", "짝", "올릴 이름"],
  ];
  const metaCells = (meta: Meta | undefined): (string | number)[] => {
    if (meta === undefined) return [];
    const pair = meta.livePath !== undefined ? `라이브 영상: ${meta.livePath}` : meta.bundle !== undefined ? `RAW 묶음: ${meta.bundle.partnerPath}` : "";
    return [
      KIND_LABEL[meta.fields.kind],
      meta.fields.taken_at_original,
      meta.fields.tz_offset,
      TAKEN_LABEL[meta.takenAtSource],
      TZ_LABEL[meta.tzSource],
      meta.locationSource === "file" ? "파일" : meta.locationSource === "takeout" ? "테이크아웃 JSON" : "",
      pair,
      meta.fields.file_name,
    ];
  };
  for (const o of plan.outcomes) {
    if (o.status === "upload") rows.push([STATUS_LABEL[o.status], o.path, folderLabel(o.folder), o.format.mime, o.size, o.sha256, "", ...metaCells(o.meta)]);
    else if (o.status === "live_video") rows.push([STATUS_LABEL[o.status], o.path, "", o.format.mime, o.size, o.sha256, `사진: ${o.photoPath}`]);
    else if (o.status === "duplicate") {
      rows.push([STATUS_LABEL[o.status], o.path, folderLabel(o.folder), o.format.mime, o.size, o.sha256, `같은 사진: ${o.keptPath}`]);
    } else rows.push([o.item === "folder" ? `${STATUS_LABEL[o.status]}(폴더째)` : STATUS_LABEL[o.status], o.path, "", "", "", "", o.reason]);
  }
  return csv(rows);
}

export function foldersCsv(plan: Plan): string {
  const rows: (string | number)[][] = [["앱 폴더", "바로 든 파일 수", "컴퓨터 폴더"]];
  // 받은 편지함은 앱에 이미 있어 만들지 않지만, 어느 컴퓨터 폴더가 그리로 가는지 보여 준다.
  const inboxFiles = plan.outcomes.filter((o) => o.status === "upload" && o.folder.length === 0).length;
  if (inboxFiles > 0 || plan.inboxSources.length > 1) rows.push(["받은 편지함(이미 있음)", inboxFiles, plan.inboxSources.join(" | ")]);
  for (const folder of plan.folders) rows.push([folderLabel(folder.names), folder.files, folder.sources.join(" | ")]);
  return csv(rows);
}

/**
 * 보고서 폴더가 고른 폴더 안인지. 글자로 한 번, 링크(심볼릭 링크, 정션, subst)를 모두 푼 실제 경로로 한 번 더 본다.
 * 링크를 거친 보고서 폴더나 링크인 고른 폴더도 원본 안으로 잡는다.
 */
export async function reportInsideRoot(p: PathApi, root: string, reportDir: string): Promise<boolean> {
  if (isInside(p, root, reportDir)) return true;
  const [realRoot, realReport] = await Promise.all([realPathOf(p, root), realPathOf(p, reportDir)]);
  return realRoot !== null && realReport !== null && isInside(p, realRoot, realReport);
}

/** 보고서를 쓰고 쓴 파일의 경로를 준다. 보고서 폴더가 원본 폴더 안이면 아무것도 쓰지 않고 멈춘다. */
export async function writeReport(p: PathApi, plan: Plan, reportDir: string, stamp: string): Promise<string[]> {
  return writeReportFiles(p, plan.root, reportDir, [
    [`파일-${stamp}.csv`, filesCsv(plan)],
    [`폴더-${stamp}.csv`, foldersCsv(plan)],
    [`요약-${stamp}.txt`, `${summarize(plan)}\n`],
  ]);
}

/**
 * 보고서 폴더에 파일 몇 개를 새로 쓴다. 이 스크립트가 보고서를 쓰는 길은 이것 하나다(견주기 보고도 여기로 쓴다).
 * 보고서 폴더가 고른 사진 폴더 안이면 아무것도 쓰지 않고 멈추고, 같은 이름의 파일이 있으면 덮지 않는다(`wx`).
 */
export async function writeReportFiles(p: PathApi, root: string, reportDir: string, entries: readonly [name: string, content: string][]): Promise<string[]> {
  if (await reportInsideRoot(p, root, reportDir)) {
    throw new Error(`보고서 폴더(${reportDir})가 고른 사진 폴더 안이에요. 원본 폴더에는 쓰지 않아요`);
  }
  await mkdir(reportDir, { recursive: true });
  const files: string[] = [];
  for (const [name, content] of entries) {
    const file = p.join(reportDir, name);
    await writeFile(file, content, { flag: "wx" });
    files.push(file);
  }
  return files;
}
