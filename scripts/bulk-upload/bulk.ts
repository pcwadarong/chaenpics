/**
 * 컴퓨터의 사진 폴더를 Chaenpics로 올리는 스크립트. 지금은 계획(plan)과 썸네일 확인(thumbs-check)만 있다.
 * 서버에 닿지 않고 원본은 읽기만 한다.
 * 계획은 폴더를 훑어 해시를 만들고, exiftool과 ffprobe로 사진 정보(찍은 때, 위치, 크기, 짝)를 읽는다.
 * 썸네일 확인은 폴더의 몇 장으로 썸네일을 만들어 보고서 폴더에 HTML 한 장으로 남긴다. 방향과 색을 눈으로 보는 용도다.
 *
 *   node bulk.ts plan "D:\사진"
 *   node bulk.ts thumbs-check "D:\사진" [--count 24]
 *
 * 보고서는 `%LOCALAPPDATA%\chaenpics-bulk\보고서`(맥, 리눅스는 `~/.chaenpics-bulk/보고서`)에 남는다.
 * `--report-dir <폴더>`로 바꿀 수 있지만 고른 사진 폴더 안은 거절한다.
 */
import { homedir } from "node:os";
import { type ExifReader, openExifReader } from "./src/exiftool.ts";
import { ffprobe } from "./src/ffprobe.ts";
import { describePlan } from "./src/metadata.ts";
import { hostPath, normalizeRoot } from "./src/paths.ts";
import { makePlan } from "./src/plan.ts";
import { reportInsideRoot, summarize, writeReport } from "./src/report.ts";
import { diskSource, rootProblem } from "./src/source.ts";
import { openThumbnailer, thumbToolProblems } from "./src/thumbs.ts";
import { runThumbsCheck, SAMPLE_COUNT, summaryLine, writeThumbsCheck } from "./src/thumbsCheck.ts";

const USAGE = [
  `쓰는 법: node bulk.ts plan "<사진 폴더>" [--report-dir "<보고서 폴더>"]`,
  `         node bulk.ts thumbs-check "<사진 폴더>" [--count ${SAMPLE_COUNT}] [--report-dir "<보고서 폴더>"]`,
].join("\n");

function defaultReportDir(): string {
  const base = process.env.LOCALAPPDATA ?? hostPath.join(homedir(), ".chaenpics-bulk");
  return process.env.LOCALAPPDATA === undefined ? hostPath.join(base, "보고서") : hostPath.join(base, "chaenpics-bulk", "보고서");
}

/** 보고서 파일 이름에 붙이는 이 컴퓨터 시각. 같은 날 여러 번 돌려도 겹치지 않게 초까지 쓴다. */
function stamp(now = new Date()): string {
  const two = (n: number) => String(n).padStart(2, "0");
  return `${now.getFullYear()}${two(now.getMonth() + 1)}${two(now.getDate())}-${two(now.getHours())}${two(now.getMinutes())}${two(now.getSeconds())}`;
}

/** 옵션 값. 없으면 기본값, 값 없이 이름만 있으면 `undefined`. */
function option(rest: readonly string[], name: string, fallback: string): string | undefined {
  const index = rest.indexOf(name);
  return index >= 0 ? rest[index + 1] : fallback;
}

/** 고른 폴더와 보고서 폴더를 확인한다. 문제가 있으면 이유를 찍고 `null`. */
async function folders(folder: string, reportDir: string): Promise<{ root: string; reports: string } | null> {
  const root = normalizeRoot(hostPath, folder);
  const reports = normalizeRoot(hostPath, reportDir);
  // 훑기는 몇 시간 걸릴 수 있어서, 고른 폴더가 없거나 보고서를 못 쓸 자리면 훑기 전에 멈춘다. 쓰는 곳도 한 번 더 막는다.
  const problem = await rootProblem(root);
  if (problem !== null) {
    console.error(problem);
    return null;
  }
  if (await reportInsideRoot(hostPath, root, reports)) {
    console.error(`보고서 폴더(${reports})가 고른 사진 폴더 안이에요. 원본 폴더에는 쓰지 않으니 다른 곳을 골라 주세요`);
    return null;
  }
  return { root, reports };
}

/** exiftool이 뜨는지. 도구가 덜 깔렸으면 몇 시간 훑은 뒤가 아니라 훑기 전에 멈춘다. */
async function exifReady(exif: ExifReader): Promise<boolean> {
  try {
    await exif.version();
    return true;
  } catch (error) {
    console.error(`exiftool을 띄우지 못했어요. scripts/bulk-upload에서 npm.cmd ci를 다시 해 주세요 (${error instanceof Error ? error.message : error})`);
    return false;
  }
}

async function plan(folder: string, reportDir: string): Promise<number> {
  const chosen = await folders(folder, reportDir);
  if (chosen === null) return 2;
  const { root, reports } = chosen;
  const probe = ffprobe();
  const exif = openExifReader();
  let plan;
  try {
    if (!(await exifReady(exif))) return 1;
    console.log(`훑는 중: ${root}`);
    const scanned = await makePlan(root, {
      path: hostPath,
      source: diskSource,
      onProgress: (done) => {
        if (done % 500 === 0) console.log(`  ${done.toLocaleString("ko-KR")}개 읽음`);
      },
    });
    console.log("사진 정보를 읽는 중");
    plan = await describePlan(scanned, {
      path: hostPath,
      source: diskSource,
      exif,
      probe,
      onProgress: (done, total) => {
        if (done % 500 === 0 || done === total) console.log(`  ${done.toLocaleString("ko-KR")} / ${total.toLocaleString("ko-KR")}`);
      },
    });
  } finally {
    // 오류로 끝나도 exiftool 프로세스가 남지 않게 한다.
    await exif.close();
  }
  console.log(`\n${summarize(plan)}\n`);
  const files = await writeReport(hostPath, plan, reports, stamp());
  console.log("자세한 목록:");
  for (const file of files) console.log(`  ${file}`);
  return 0;
}

async function thumbsCheck(folder: string, reportDir: string, count: number): Promise<number> {
  const chosen = await folders(folder, reportDir);
  if (chosen === null) return 2;
  const problems = await thumbToolProblems();
  if (problems.length > 0) {
    for (const problem of problems) console.error(problem);
    return 1;
  }
  const exif = openExifReader();
  let thumbs;
  try {
    if (!(await exifReady(exif))) return 1;
    thumbs = openThumbnailer({ exif });
    console.log(`몇 장을 골라 썸네일을 만드는 중: ${chosen.root}`);
    const check = await runThumbsCheck(chosen.root, {
      path: hostPath,
      source: diskSource,
      exif,
      probe: ffprobe(),
      thumbs,
      count,
      onProgress: (done, total) => console.log(`  ${done} / ${total}`),
    });
    const html = await writeThumbsCheck(hostPath, check, chosen.reports, stamp());
    console.log(`\n${summaryLine(check)}`);
    console.log(`이 파일을 열어 방향과 색을 봐 주세요:\n  ${html}`);
    const halted = thumbs.halted();
    if (halted !== null) {
      console.error(`\n중간에 멈췄어요: ${halted}`);
      return 1;
    }
    return 0;
  } finally {
    // 오류로 끝나도 작업 스레드, ffmpeg, exiftool이 남지 않게 한다.
    await thumbs?.close();
    await exif.close();
  }
}

async function main(args: string[]): Promise<number> {
  const [command, folder, ...rest] = args;
  const reportDir = option(rest, "--report-dir", defaultReportDir());
  if (folder === undefined || reportDir === undefined) {
    console.error(USAGE);
    return 2;
  }
  if (command === "plan") return plan(folder, reportDir);
  if (command === "thumbs-check") {
    const count = Number(option(rest, "--count", String(SAMPLE_COUNT)));
    if (!Number.isInteger(count) || count < 1) {
      console.error(USAGE);
      return 2;
    }
    return thumbsCheck(folder, reportDir, count);
  }
  console.error(USAGE);
  return 2;
}

main(process.argv.slice(2)).then(
  (code) => {
    process.exitCode = code;
  },
  (error: unknown) => {
    console.error(error instanceof Error ? error.message : error);
    process.exitCode = 1;
  },
);
