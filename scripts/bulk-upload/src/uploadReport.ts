/**
 * 올리기가 끝난 뒤 훑은 항목마다 끝을 하나씩 정한다. 올림 + 건너뜀 + 못 올림이 훑은 항목 수와 같아야 보고를 만든다.
 *
 *   새로 올림(견주기)   → 올리기의 결과(upload.ts)
 *   이미 있음           → 건너뜀(폴더는 그대로). 라이브 영상이 서버에 없으면 그 영상은 못 올림
 *   휴지통에 있음        → 못 올림(되살리지 않는다. 앱의 휴지통에서)
 *   같은 사진, 사진 아님 → 건너뜀
 *   못 올림, 따라가지 않음 → 못 올림
 */
import type { Comparison, Matched, Note } from "./compare.ts";
import type { Bucket, FileResult, Halt, UploadRun } from "./upload.ts";

export type Final = {
  rows: { path: string; result: FileResult }[];
  counts: Record<Bucket, number>;
  /** 올린 사진 가운데 라이브 영상 파일 수. */
  liveUploaded: number;
  /** 다시 실행하면 이어서 될 수 있는 못 올림 수. */
  retryable: number;
  halt: Halt | null;
  halfPairs: number;
};

const LIVE_NOTE: Partial<Record<Note, string>> = {
  live_without_video: "사진이 영상 없이 이미 서버에 있어 라이브 영상은 올리지 않았어요",
  live_other_video: "사진이 다른 영상과 묶여 이미 서버에 있어 라이브 영상은 올리지 않았어요",
};

export function account(c: Comparison, run: UploadRun): Final {
  const byPath = new Map<string, Matched>(c.matched.map((m) => [m.outcome.path, m]));
  const rows: Final["rows"] = [];
  const fromRun = (path: string): FileResult => {
    const result = run.results.get(path);
    // 새로 올릴 파일인데 끝이 없으면 셈이 틀린 것이다. 거짓 보고를 만들지 않는다.
    if (result === undefined) throw new Error(`올리기 결과가 없는 파일이 있어요: ${path}`);
    return result;
  };
  for (const o of c.plan.outcomes) {
    let result: FileResult;
    if (o.status === "upload") {
      const m = byPath.get(o.path)!;
      if (m.verdict === "new") result = fromRun(o.path);
      else if (m.verdict === "exists") result = { bucket: "skipped", reason: "이미 서버에 있어요(서버의 폴더 그대로)", photoId: m.serverPhoto!.id };
      else result = trashed(m);
    } else if (o.status === "live_video") {
      const photo = byPath.get(o.photoPath)!;
      if (photo.verdict === "new") result = fromRun(o.path);
      else if (photo.verdict === "trash") result = trashed(photo);
      else {
        const note = photo.notes.map((n) => LIVE_NOTE[n]).find((text) => text !== undefined);
        result = note === undefined ? { bucket: "skipped", reason: "라이브 영상, 사진과 함께 이미 서버에 있어요", photoId: photo.serverPhoto!.id } : { bucket: "left", reason: note };
      }
    } else if (o.status === "duplicate") result = { bucket: "skipped", reason: `같은 사진을 ${o.keptPath}로 올려요` };
    else if (o.status === "skipped") result = { bucket: "skipped", reason: o.reason };
    else result = { bucket: "left", reason: o.reason };
    rows.push({ path: o.path, result });
  }
  const counts: Record<Bucket, number> = { uploaded: 0, skipped: 0, left: 0 };
  for (const { result } of rows) counts[result.bucket]++;
  const total = counts.uploaded + counts.skipped + counts.left;
  if (total !== c.plan.outcomes.length || rows.length !== c.plan.outcomes.length) {
    throw new Error(`합계가 맞지 않아요: 훑은 항목 ${c.plan.outcomes.length}개, 나눈 합 ${total}개`);
  }
  const liveUploaded = c.plan.outcomes.filter((o) => o.status === "live_video" && run.results.get(o.path)?.bucket === "uploaded").length;
  const retryable = rows.filter(({ result }) => result.bucket === "left" && result.retry === true).length;
  return { rows, counts, liveUploaded, retryable, halt: run.halt, halfPairs: run.halfPairs };
}

function trashed(m: Matched): FileResult {
  const purging = m.notes.includes("purging") ? " 휴지통 비우기가 지우는 중이에요." : "";
  return { bucket: "left", reason: `휴지통에 있어요. 다시 올리거나 되살리지 않았어요.${purging} 살리려면 앱의 휴지통에서(30일이 지나면 지워져요)`, photoId: m.serverPhoto!.id };
}

const count = (n: number) => n.toLocaleString("ko-KR");
/** 이유를 묶을 때 경로 부분(괄호 안)은 빼고 본다. */
export const reasonKey = (reason: string) => reason.replace(/\([^)]*[\\/][^)]*\)/g, "").trim();

const BUCKET_LABEL: Record<Bucket, string> = { uploaded: "올림", skipped: "건너뜀", left: "못 올림" };

export function finalSummary(f: Final, header: string): string {
  const lines = [header, "", "올리기 결과"];
  const live = f.liveUploaded > 0 ? ` (라이브 영상 ${count(f.liveUploaded)}개 포함)` : "";
  lines.push(`  올림      ${count(f.counts.uploaded)}개${live}`);
  const grouped = (bucket: Bucket) => {
    const groups = new Map<string, number>();
    for (const { result } of f.rows) if (result.bucket === bucket) groups.set(reasonKey(result.reason), (groups.get(reasonKey(result.reason)) ?? 0) + 1);
    return [...groups].sort((a, b) => b[1] - a[1]).map(([reason, n]) => `      ${reason} ${count(n)}`);
  };
  lines.push(`  건너뜀    ${count(f.counts.skipped)}개`, ...grouped("skipped"));
  lines.push(`  못 올림   ${count(f.counts.left)}개`, ...grouped("left"));
  lines.push(
    "",
    `합계: 훑은 항목 ${count(f.rows.length)}개 = 올림 ${count(f.counts.uploaded)} + 건너뜀 ${count(f.counts.skipped)} + 못 올림 ${count(f.counts.left)}`,
  );
  if (f.halfPairs > 0) lines.push(`!! 짝 가운데 하나만 올라간 RAW 묶음 ${count(f.halfPairs)}개. 끝난 것이 아니에요. 다시 실행하면 나머지를 같은 묶음으로 이어 올려요`);
  if (f.halt !== null) lines.push("", `멈춘 까닭: ${f.halt.message}`);
  if (f.retryable > 0) lines.push(`다시 실행하면 이어서 할 것 ${count(f.retryable)}개: 같은 명령을 다시 실행해 주세요. 서버와 다시 견줘 남은 것만 올려요`);
  return lines.join("\n");
}

export function finalRows(f: Final): (string | number)[][] {
  const rows: (string | number)[][] = [["결과", "컴퓨터 경로", "이유", "서버 사진 id", "다시 실행하면 이어짐"]];
  for (const { path, result } of f.rows) rows.push([BUCKET_LABEL[result.bucket], path, result.reason, result.photoId ?? "", result.retry === true ? "예" : ""]);
  return rows;
}
