/**
 * 계획을 사람이 읽는 요약과 CSV로 남긴다. 이 스크립트에서 파일을 쓰는 곳은 여기 하나이고,
 * 보고서 폴더가 고른 맨 위 폴더 안이면 쓰지 않는다(원본 폴더에는 아무것도 쓰지 않는다, AGENTS.md 0-4).
 */
import { mkdir, writeFile } from "node:fs/promises";
import { isInside, type PathApi } from "./paths.ts";
import type { Outcome, Plan } from "./plan.ts";

const STATUS_LABEL: Record<Outcome["status"], string> = {
  upload: "올림",
  duplicate: "같은 사진, 건너뜀",
  rejected: "못 올림",
  skipped: "사진 아님, 건너뜀",
};

const folderLabel = (names: readonly string[]) => (names.length === 0 ? "받은 편지함" : names.join(" / "));

const GB = 1024 ** 3;
const size = (bytes: number) => (bytes >= GB ? `${(bytes / GB).toFixed(1)}GB` : `${(bytes / 1024 ** 2).toFixed(1)}MB`);
const count = (n: number) => n.toLocaleString("ko-KR");

/** 이유별로 센 줄. 많은 것부터. */
function byReason(outcomes: readonly Outcome[]): string[] {
  const counts = new Map<string, number>();
  for (const outcome of outcomes) if ("reason" in outcome) counts.set(outcome.reason, (counts.get(outcome.reason) ?? 0) + 1);
  return [...counts].sort((a, b) => b[1] - a[1]).map(([reason, n]) => `    ${reason} ${count(n)}`);
}

export function summarize(plan: Plan): string {
  const of = <S extends Outcome["status"]>(status: S) => plan.outcomes.filter((o): o is Extract<Outcome, { status: S }> => o.status === status);
  const uploads = of("upload");
  const photos = uploads.filter((o) => o.format.kind === "photo").length;
  const merged = plan.folders.filter((folder) => folder.sources.length > 1);
  const depth = Math.max(0, ...plan.folders.map((folder) => folder.names.length));
  const lines = [
    `고른 폴더: ${plan.root}`,
    "",
    `올릴 것        ${count(uploads.length)}개  ${size(uploads.reduce((sum, o) => sum + o.size, 0))}   (사진 ${count(photos)} · 영상 ${count(uploads.length - photos)})`,
    `받은 편지함     ${count(uploads.filter((o) => o.folder.length === 0).length)}개`,
    `만들 폴더       ${count(plan.folders.length)}개   가장 깊은 곳 ${depth}단계`,
  ];
  if (merged.length > 0) lines.push(`이름이 같아져 합친 폴더 ${count(merged.length)}개 (자모가 풀린 이름이나 앞뒤 공백)`);
  lines.push(`같은 사진, 건너뜀 ${count(of("duplicate").length)}개 (글자 순으로 첫 폴더에만 넣음)`);
  const rejected = of("rejected");
  lines.push(`못 올림          ${count(rejected.length)}개`, ...byReason(rejected));
  const skipped = of("skipped");
  lines.push(`사진 아님, 건너뜀 ${count(skipped.length)}개`, ...byReason(skipped));
  return lines.join("\n");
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
const csv = (rows: (string | number)[][]) => `\uFEFF${rows.map((row) => row.map(cell).join(",")).join("\r\n")}\r\n`;

export function filesCsv(plan: Plan): string {
  const rows: (string | number)[][] = [["결과", "컴퓨터 경로", "앱 폴더", "형식", "크기(바이트)", "SHA-256", "이유"]];
  for (const o of plan.outcomes) {
    if (o.status === "upload") rows.push([STATUS_LABEL[o.status], o.path, folderLabel(o.folder), o.format.mime, o.size, o.sha256, ""]);
    else if (o.status === "duplicate") {
      rows.push([STATUS_LABEL[o.status], o.path, folderLabel(o.folder), o.format.mime, o.size, o.sha256, `같은 사진: ${o.keptPath}`]);
    } else rows.push([STATUS_LABEL[o.status], o.path, "", "", "", "", o.reason]);
  }
  return csv(rows);
}

export function foldersCsv(plan: Plan): string {
  const rows: (string | number)[][] = [["앱 폴더", "바로 든 파일 수", "컴퓨터 폴더"]];
  for (const folder of plan.folders) rows.push([folderLabel(folder.names), folder.files, folder.sources.join(" | ")]);
  return csv(rows);
}

/** 보고서를 쓰고 쓴 파일의 경로를 준다. 보고서 폴더가 원본 폴더 안이면 아무것도 쓰지 않고 멈춘다. */
export async function writeReport(p: PathApi, plan: Plan, reportDir: string, stamp: string): Promise<string[]> {
  if (isInside(p, plan.root, reportDir)) throw new Error(`보고서 폴더(${reportDir})가 고른 사진 폴더 안이에요. 원본 폴더에는 쓰지 않아요`);
  await mkdir(reportDir, { recursive: true });
  const files = [p.join(reportDir, `파일-${stamp}.csv`), p.join(reportDir, `폴더-${stamp}.csv`), p.join(reportDir, `요약-${stamp}.txt`)];
  await writeFile(files[0]!, filesCsv(plan), { flag: "wx" });
  await writeFile(files[1]!, foldersCsv(plan), { flag: "wx" });
  await writeFile(files[2]!, `${summarize(plan)}\n`, { flag: "wx" });
  return files;
}
