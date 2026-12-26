/**
 * 컴퓨터의 사진 폴더를 Chaenpics로 올리는 스크립트. 지금은 계획(plan)만 있다. 서버에 닿지 않고 원본은 읽기만 한다.
 * 계획은 폴더를 훑어 해시를 만들고, exiftool과 ffprobe로 사진 정보(찍은 때, 위치, 크기, 짝)를 읽는다.
 *
 *   node bulk.ts plan "D:\사진"
 *
 * 보고서는 `%LOCALAPPDATA%\chaenpics-bulk\보고서`(맥, 리눅스는 `~/.chaenpics-bulk/보고서`)에 남는다.
 * `--report-dir <폴더>`로 바꿀 수 있지만 고른 사진 폴더 안은 거절한다.
 */
import { homedir } from "node:os";
import { openExifReader } from "./src/exiftool.ts";
import { ffprobe } from "./src/ffprobe.ts";
import { describePlan } from "./src/metadata.ts";
import { hostPath, normalizeRoot } from "./src/paths.ts";
import { makePlan } from "./src/plan.ts";
import { reportInsideRoot, summarize, writeReport } from "./src/report.ts";
import { diskSource, rootProblem } from "./src/source.ts";

const USAGE = `쓰는 법: node bulk.ts plan "<사진 폴더>" [--report-dir "<보고서 폴더>"]`;

function defaultReportDir(): string {
  const base = process.env.LOCALAPPDATA ?? hostPath.join(homedir(), ".chaenpics-bulk");
  return process.env.LOCALAPPDATA === undefined ? hostPath.join(base, "보고서") : hostPath.join(base, "chaenpics-bulk", "보고서");
}

/** 보고서 파일 이름에 붙이는 이 컴퓨터 시각. 같은 날 여러 번 돌려도 겹치지 않게 초까지 쓴다. */
function stamp(now = new Date()): string {
  const two = (n: number) => String(n).padStart(2, "0");
  return `${now.getFullYear()}${two(now.getMonth() + 1)}${two(now.getDate())}-${two(now.getHours())}${two(now.getMinutes())}${two(now.getSeconds())}`;
}

async function main(args: string[]): Promise<number> {
  const [command, folder, ...rest] = args;
  if (command !== "plan" || folder === undefined) {
    console.error(USAGE);
    return 2;
  }
  const reportIndex = rest.indexOf("--report-dir");
  const reportDir = reportIndex >= 0 ? rest[reportIndex + 1] : defaultReportDir();
  if (reportDir === undefined) {
    console.error(USAGE);
    return 2;
  }

  const root = normalizeRoot(hostPath, folder);
  const reports = normalizeRoot(hostPath, reportDir);
  // 훑기는 몇 시간 걸릴 수 있어서, 고른 폴더가 없거나 보고서를 못 쓸 자리면 훑기 전에 멈춘다. `writeReport`도 한 번 더 막는다.
  const problem = await rootProblem(root);
  if (problem !== null) {
    console.error(problem);
    return 2;
  }
  if (await reportInsideRoot(hostPath, root, reports)) {
    console.error(`보고서 폴더(${reports})가 고른 사진 폴더 안이에요. 원본 폴더에는 쓰지 않으니 다른 곳을 골라 주세요`);
    return 2;
  }
  // 도구가 덜 깔렸으면 몇 시간 훑은 뒤가 아니라 훑기 전에 멈춘다.
  const probe = ffprobe();
  const exif = openExifReader();
  let plan;
  try {
    try {
      await exif.version();
    } catch (error) {
      console.error(`exiftool을 띄우지 못했어요. scripts/bulk-upload에서 npm ci를 다시 해 주세요 (${error instanceof Error ? error.message : error})`);
      return 1;
    }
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

main(process.argv.slice(2)).then(
  (code) => {
    process.exitCode = code;
  },
  (error: unknown) => {
    console.error(error instanceof Error ? error.message : error);
    process.exitCode = 1;
  },
);
