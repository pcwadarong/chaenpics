/**
 * 컴퓨터의 사진 폴더를 Chaenpics로 올리는 스크립트. 원본은 읽기만 한다.
 * 계획(plan)은 폴더를 훑어 해시를 만들고, exiftool과 ffprobe로 사진 정보(찍은 때, 위치, 크기, 짝)를 읽는다.
 * 썸네일 확인(thumbs-check)은 폴더의 몇 장으로 썸네일을 만들어 보고서 폴더에 HTML 한 장으로 남긴다. 방향과 색을 눈으로 보는 용도다.
 * 견주기(compare)는 웹 로그인 쿠키를 화면에 보이지 않게 받아 서버의 폴더, 사진, 휴지통 목록과 계획을 맞춰 본다. 쿠키는 메모리에만 둔다.
 * 올리기(upload)는 견주기를 한 뒤 장 수를 직접 쳐야 새 사진만 올린다(`src/upload.ts`). 끊겨도 같은 명령을 다시 치면 남은 것만 한다.
 * 확인(verify)은 견주기와 같이 읽기만 하고, 파일마다 서버에 있는지 나눠 "모두 N = ..."으로 보인다(`src/verify.ts`).
 * 연습 폴더(make-sample)는 레포의 가짜 사진으로 staging 연습용 폴더를 만든다(`src/sample.ts`). 서버에 닿지 않는다.
 *
 *   node bulk.ts plan "D:\사진"
 *   node bulk.ts thumbs-check "D:\사진" [--count 24]
 *   node bulk.ts compare "D:\사진" --server https://<웹 뷰어 주소>/api
 *   node bulk.ts upload "D:\사진" --server https://<웹 뷰어 주소>/api
 *   node bulk.ts verify "D:\사진" --server https://<웹 뷰어 주소>/api
 *   node bulk.ts make-sample "C:\Users\나\Desktop\연습 사진"
 *
 * 보고서는 `%LOCALAPPDATA%\chaenpics-bulk\보고서`(맥, 리눅스는 `~/.chaenpics-bulk/보고서`)에 남는다.
 * `--report-dir <폴더>`로 바꿀 수 있지만 고른 사진 폴더 안은 거절한다.
 */
import { homedir } from "node:os";
import { type ExifReader, openExifReader } from "./src/exiftool.ts";
import { ffprobe } from "./src/ffprobe.ts";
import { describePlan } from "./src/metadata.ts";
import { hostPath, normalizeRoot } from "./src/paths.ts";
import { makePlan, type Plan } from "./src/plan.ts";
import { compare, type Comparison, comparisonRows, folderRows, readSnapshot, serverLine, type Snapshot, summarizeComparison } from "./src/compare.ts";
import { confirmUpload, countLabel, sizeLabel } from "./src/confirm.ts";
import { Cancelled, NotTerminal, openPrompt, type Prompt } from "./src/prompt.ts";
import { csv, filesCsv, reportInsideRoot, summarize, writeReport, writeReportFiles } from "./src/report.ts";
import { type Client, KIND_LABEL, openClient, parseServer, type Server, SESSION_COOKIE, sessionValue, SignedOut } from "./src/server.ts";
import { diskSource, readStream, rootProblem } from "./src/source.ts";
import { openThumbnailer, type Thumbnailer, thumbToolProblems } from "./src/thumbs.ts";
import { type Progress, runUpload } from "./src/upload.ts";
import { account, finalRows, finalSummary } from "./src/uploadReport.ts";
import { runThumbsCheck, SAMPLE_COUNT, summaryLine, writeThumbsCheck } from "./src/thumbsCheck.ts";
import { makeSample } from "./src/sample.ts";
import { missingRows, notOnServer, verify, verifyRows, verifySummary } from "./src/verify.ts";

const USAGE = [
  `쓰는 법: node bulk.ts plan "<사진 폴더>" [--report-dir "<보고서 폴더>"]`,
  `         node bulk.ts thumbs-check "<사진 폴더>" [--count ${SAMPLE_COUNT}] [--report-dir "<보고서 폴더>"]`,
  `         node bulk.ts compare "<사진 폴더>" --server https://<API 주소> [--report-dir "<보고서 폴더>"]`,
  `         node bulk.ts upload "<사진 폴더>" --server https://<API 주소> [--report-dir "<보고서 폴더>"]`,
  `         node bulk.ts verify "<사진 폴더>" --server https://<API 주소> [--report-dir "<보고서 폴더>"]`,
  `         node bulk.ts make-sample "<새로 만들 연습 폴더>"`,
].join("\n");

function defaultReportDir(): string {
  const base = process.env.LOCALAPPDATA ?? hostPath.join(homedir(), ".chaenpics-bulk");
  return process.env.LOCALAPPDATA === undefined ? hostPath.join(base, "보고서") : hostPath.join(base, "chaenpics-bulk", "보고서");
}

/**
 * 보고서 파일 이름에 붙이는 이 컴퓨터 시각. 밀리초까지 쓴다. 보고서는 덮어쓰지 않아서(`wx`), 같은 초에 다시 실행하면
 * (장 수를 틀리게 친 뒤 바로 다시 치는 경우) 이름이 겹쳐 그 실행이 멈춘다.
 */
function stamp(now = new Date()): string {
  const two = (n: number) => String(n).padStart(2, "0");
  const date = `${now.getFullYear()}${two(now.getMonth() + 1)}${two(now.getDate())}`;
  return `${date}-${two(now.getHours())}${two(now.getMinutes())}${two(now.getSeconds())}-${String(now.getMilliseconds()).padStart(3, "0")}`;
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

/** 고른 폴더를 훑고 사진 정보까지 읽은 계획. exiftool이 뜨지 않으면 `null`. */
async function scan(root: string): Promise<Plan | null> {
  const probe = ffprobe();
  const exif = openExifReader();
  try {
    if (!(await exifReady(exif))) return null;
    console.log(`훑는 중: ${root}`);
    const scanned = await makePlan(root, {
      path: hostPath,
      source: diskSource,
      onProgress: (done) => {
        if (done % 500 === 0) console.log(`  ${done.toLocaleString("ko-KR")}개 읽음`);
      },
    });
    console.log("사진 정보를 읽는 중");
    return await describePlan(scanned, {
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
}

async function plan(folder: string, reportDir: string): Promise<number> {
  const chosen = await folders(folder, reportDir);
  if (chosen === null) return 2;
  const scanned = await scan(chosen.root);
  if (scanned === null) return 1;
  console.log(`\n${summarize(scanned)}\n`);
  const files = await writeReport(hostPath, scanned, chosen.reports, stamp());
  console.log("자세한 목록:");
  for (const file of files) console.log(`  ${file}`);
  return 0;
}

/** 로그인을 몇 번까지 다시 묻나. 401이면 값을 다시 붙여 넣게 한다. */
const LOGIN_ATTEMPTS = 3;

const COOKIE_HELP = [
  `웹 뷰어의 로그인 값(${SESSION_COOKIE})이 필요해요. 값은 메모리에만 두고 파일이나 화면에 남기지 않아요.`,
  "  1. 브라우저로 웹 뷰어에 로그인해요",
  "  2. F12 → 애플리케이션(Application) → 쿠키(Cookies) → 웹 뷰어 주소",
  `  3. ${SESSION_COOKIE} 줄의 값(Value)을 두 번 눌러 복사해요`,
].join("\n");

/** 쿠키를 받아 서버에 한 번 물어본다. 401이면 다시 묻는다. 끝내 안 되거나 Ctrl+C면 `null`. */
async function login(server: Server, prompt: Prompt, beforeAnnounce: () => void = () => {}): Promise<Client | null> {
  console.log(COOKIE_HELP);
  for (let attempt = 1; attempt <= LOGIN_ATTEMPTS; attempt++) {
    let pasted: string | null;
    try {
      pasted = await prompt.hidden(`값을 붙여 넣고 Enter (Ctrl+V 또는 마우스 오른쪽 클릭, 화면에는 보이지 않아요): `);
    } catch (error) {
      if (error instanceof Cancelled) return null;
      throw error;
    }
    if (pasted === null) return null;
    const value = sessionValue(pasted);
    if (value === null) {
      // 붙여 넣은 글은 되찍지 않는다. 쿠키 전체나 다른 값일 수 있다.
      console.error(`붙여 넣은 값의 모양이 ${SESSION_COOKIE} 값과 달라요. 값(Value) 칸만 복사해 주세요`);
      continue;
    }
    const client = openClient(server, value);
    try {
      await client.request("GET /folders/inbox");
      beforeAnnounce();
      console.log("로그인됐어요.");
      return client;
    } catch (error) {
      if (!(error instanceof SignedOut)) throw error;
      console.error(error.message);
    }
  }
  return null;
}

async function readServer(client: Client): Promise<Snapshot> {
  return readSnapshot(client, (what, pages) => {
    if (pages % 10 === 0) console.log(`  ${what} 목록 ${pages}쪽 받음`);
  });
}

/**
 * 붙여 넣은 값이 서버에서 언제까지 통하는지. 로그인한 뒤에는 성공이든 오류든 끝날 때 늘 보여 준다.
 * 웹 세션은 서명된 값이라 서버에 끊을 목록이 없다(`api/src/routes/auth.ts`). 남은 기간이 15일 아래일 때 쓰면
 * 새 30일 값을 받는다(`needsRenewal`). 모든 세션을 끊는 길은 `SESSION_SECRET`을 바꾸는 것 하나다(앱 세션도 같은 비밀 값).
 */
function sessionNotice(server: Server): string {
  return [
    "",
    "붙여 넣은 로그인 값은 이 창이 끝나면 이 PC의 메모리에서 사라져요. 하지만 값 자체는 서버에서 아직 통해요.",
    "  - 웹에서 로그아웃해도 브라우저의 쿠키만 지워지고, 복사한 값은 끊기지 않아요",
    "  - 아무도 그 값을 쓰지 않으면 길어야 30일 뒤에 끊겨요. 누가 계속 쓰면 그때마다 늘어나요",
    `  - 값이 샜다고 생각되면 이 서버(${KIND_LABEL[server.kind]}  ${server.base})의 SESSION_SECRET을 새 값으로 바꿔요.`,
    "    순서는 docs/BULK_UPLOAD.md \"로그인 값 끊기\"에 있어요. 새 값이 화면에 남지 않는 명령이에요",
    "    바로 끊기고, 그 서버의 폰과 웹 모두 다시 로그인해야 해요",
    "복사해 둔 곳(메모장 등)이 있으면 지우고, Win+V → 모두 지우기로 클립보드 기록도 지워 주세요.",
  ].join("\n");
}

/**
 * 잠자기를 스크립트가 막으려면 자식 프로세스가 필요한데, 읽기 전용 시험은 ffprobe·ffmpeg 말고 자식 프로세스를 막는다.
 * 그 검사를 풀지 않고 안내만 한다. 시스템 설정은 바꾸지 않는다.
 */
const SLEEP_NOTICE = [
  "올리는 동안 PC가 잠들면 연결이 끊겨요. 오래 걸리면 전원 설정에서 잠자기를 잠시 '안 함'으로 두고, 끝나면 되돌려 주세요.",
  "끊겨도 같은 명령을 다시 실행하면 서버와 견줘 남은 것만 올려요.",
].join("\n");

/** 시험만 표준 입력을 파이프로 받는다. 실제 실행에서는 터미널이 아니면 로그인 값을 받지 않는다(`src/prompt.ts`). */
const PIPED_FOR_TESTS = process.env.CHAENPICS_BULK_PIPED_INPUT_FOR_TESTS === "1";

/**
 * 서버에 로그인해 지금 목록을 받고, 폴더를 훑은 계획과 견준다. 견주기만이면 서버에는 읽기만 하고 아무것도 올리거나 만들지 않는다.
 * 서버 목록은 두 번 받는다. 처음은 훑기 전에 서버를 보여 주고 목록을 끝까지 받을 수 있는지 보려고,
 * 두 번째는 몇 시간 훑는 동안 바뀐 것을 반영하려고.
 * 훑은 결과는 두 번째 목록을 받기 전에 계획 보고서로 먼저 남긴다. 목록을 못 받아도 몇 시간의 훑기를 잃지 않게.
 * `upload`면 견준 뒤 장 수를 직접 쳐야 새 사진을 올린다(`uploadAfterCompare`). `verify`면 견준 결과로 파일마다 서버에 있는지 보고한다.
 */
async function compareCommand(folder: string, reportDir: string, serverInput: string, mode: "compare" | "upload" | "verify"): Promise<number> {
  const upload = mode === "upload";
  const server = parseServer(serverInput);
  if ("error" in server) {
    console.error(server.error);
    return 2;
  }
  const chosen = await folders(folder, reportDir);
  if (chosen === null) return 2;
  if (!process.stdin.isTTY && !PIPED_FOR_TESTS) {
    console.error(new NotTerminal().message);
    // 윈도우의 Git Bash(mintty)는 Node에 터미널로 보이지 않는다. 문서는 PowerShell 기준이다.
    if (process.env.MSYSTEM !== undefined) console.error("Git Bash 창에서는 붙여 넣기를 받을 수 없어요. PowerShell 창을 열어 같은 명령을 실행해 주세요");
    return 2;
  }
  if (upload) {
    // 몇 시간 훑은 뒤가 아니라 로그인 전에 도구가 덜 깔린 것을 알린다.
    const problems = await thumbToolProblems();
    if (problems.length > 0) {
      for (const problem of problems) console.error(problem);
      return 1;
    }
  }
  console.log(`서버: ${KIND_LABEL[server.kind]}  ${server.base}\n`);

  const prompt = openPrompt(process.stdin, process.stdout, { allowPiped: PIPED_FOR_TESTS });
  let client: Client | null = null;
  let loggedIn = false;
  const onInterrupt = () => {
    console.log(`\n멈췄어요. 아무것도 올리지 않았어요.${sessionNotice(server)}`);
    process.exit(130);
  };
  try {
    // 훑는 몇 시간 사이에 Ctrl+C로 끝내면 finally가 돌지 않는다. 그때도 로그인 값 안내를 보여 주고 끝낸다.
    // "로그인됐어요"를 찍기 전에 건다. 찍은 뒤에 걸면 그 사이의 Ctrl+C가 안내 없이 프로세스를 끝낸다.
    client = await login(server, prompt, () => process.once("SIGINT", onInterrupt));
    loggedIn = client !== null;
    if (client === null) {
      console.error("로그인하지 못해 멈췄어요. 아무것도 올리지 않았어요");
      return 1;
    }
    /** 목록을 받다 401이 나면(값이 만료됐거나 서버의 비밀 값이 바뀜) 다시 붙여 넣게 한다. */
    const readWithLogin = async (): Promise<Snapshot | null> => {
      for (;;) {
        try {
          return await readServer(client!);
        } catch (error) {
          if (!(error instanceof SignedOut)) throw error;
          console.error(error.message);
          client = await login(server, prompt);
          if (client === null) return null;
        }
      }
    };

    const before = await readWithLogin();
    if (before === null) return 1;
    console.log(`\n${serverLine(KIND_LABEL[server.kind], server.base, before)}\n`);
    const scanned = await scan(chosen.root);
    if (scanned === null) return 1;
    const at = stamp();
    const planFiles = await writeReportFiles(hostPath, chosen.root, chosen.reports, [
      [`요약-${at}.txt`, `${summarize(scanned)}\n`],
      [`파일-${at}.csv`, filesCsv(scanned)],
    ]);
    console.log("훑은 결과를 계획 보고서로 남겼어요:");
    for (const file of planFiles) console.log(`  ${file}`);
    console.log("서버의 지금 목록을 다시 받는 중");
    const snapshot = await readWithLogin();
    if (snapshot === null) {
      console.error("로그인하지 못해 견주지 못했어요. 계획 보고서는 위에 남아 있어요");
      return 1;
    }
    const comparison = compare(scanned, snapshot);
    if (mode === "verify") return await verifyReport(comparison, server, chosen, at, planFiles);
    const summary = summarizeComparison(comparison, serverLine(KIND_LABEL[server.kind], server.base, snapshot));
    const files = await writeReportFiles(hostPath, chosen.root, chosen.reports, [
      [`견주기-${at}.txt`, `${summary}\n`],
      [`견주기-파일-${at}.csv`, csv(comparisonRows(comparison))],
      [`견주기-폴더-${at}.csv`, csv(folderRows(comparison))],
    ]);
    console.log(`\n${summary}\n`);
    console.log("자세한 목록:");
    for (const file of [...files, ...planFiles]) console.log(`  ${file}`);
    if (!upload) return 0;
    return await uploadAfterCompare({
      server,
      prompt,
      comparison,
      root: chosen.root,
      reports: chosen.reports,
      client: () => client!,
      setClient: (next) => (client = next),
      // 올리기를 시작하면 "아무것도 올리지 않았어요"가 사실이 아니다. 올리기의 Ctrl+C(하던 사진까지 마치고 멈춤)로 넘긴다.
      releaseInterrupt: () => process.off("SIGINT", onInterrupt),
    });
  } finally {
    prompt.close();
    // 서버가 받은 값을 한 번이라도 붙여 넣었으면, 오류로 끝나도 알린다.
    process.off("SIGINT", onInterrupt);
    if (loggedIn) console.log(sessionNotice(server));
  }
}

/** 견준 결과로 파일마다 서버에 있는지 나눠 보고한다. 서버에 없는 파일이 하나라도 있으면 1. */
async function verifyReport(
  comparison: Comparison,
  server: Server,
  chosen: { root: string; reports: string },
  at: string,
  planFiles: readonly string[],
): Promise<number> {
  const result = verify(comparison);
  const unfollowed = comparison.plan.outcomes.filter((o) => o.status === "unfollowed").length;
  const summary = verifySummary(result, serverLine(KIND_LABEL[server.kind], server.base, comparison.snapshot), unfollowed);
  const [summaryFile, filesFile, missingFile] = await writeReportFiles(hostPath, chosen.root, chosen.reports, [
    [`확인-${at}.txt`, `${summary}\n`],
    [`확인-파일-${at}.csv`, csv(verifyRows(result))],
    [`확인-서버에-없음-${at}.csv`, csv(missingRows(result))],
  ]);
  console.log(`\n${summary}\n`);
  console.log(`서버에 없는 파일 목록: ${missingFile}`);
  console.log("자세한 목록:");
  for (const file of [summaryFile, filesFile, ...planFiles]) console.log(`  ${file}`);
  return notOnServer(result) === 0 ? 0 : 1;
}

/** 시험만 다시 보내기 전 기다림을 줄인다. 실제 실행은 2초, 8초를 기다린다(`src/upload.ts`). */
const FAST_RETRY_FOR_TESTS = process.env.CHAENPICS_BULK_FAST_RETRY_FOR_TESTS === "1";

/** 지난 진행 줄을 찍은 시각. 너무 자주 찍지 않는다. */
let lastProgressAt = 0;

function progressLine(p: Progress, startedAt: number): string {
  const elapsed = (Date.now() - startedAt) / 1000;
  const percent = p.total === 0 ? 100 : Math.floor((p.done / p.total) * 100);
  let eta = "";
  if (p.doneBytes > 0 && p.done < p.total && elapsed > 5) {
    const seconds = ((p.totalBytes - p.doneBytes) / p.doneBytes) * elapsed;
    eta = ` · 남은 시간 약 ${seconds >= 3600 ? `${(seconds / 3600).toFixed(1)}시간` : `${Math.max(1, Math.round(seconds / 60))}분`}(지금까지 속도로 어림)`;
  }
  return `  진행 ${countLabel(p.done)} / ${countLabel(p.total)}장 (${percent}%) · 올림 ${countLabel(p.uploaded)} · ${sizeLabel(p.doneBytes)} / ${sizeLabel(p.totalBytes)}${eta}`;
}

type UploadContext = {
  server: Server;
  prompt: Prompt;
  comparison: Comparison;
  root: string;
  reports: string;
  client(): Client;
  setClient(client: Client): void;
  /** 견주기 동안의 Ctrl+C(바로 끝냄)를 내려놓는다. */
  releaseInterrupt(): void;
};

/**
 * 견준 결과를 보여 준 뒤 확인을 받고 올린다. prod면 "prod"를, 그다음 올릴 장 수를 그대로 쳐야 시작한다(AGENTS.md 0-6).
 * 끝나면(멈춰도) 파일마다의 결과를 보고서로 남기고 올림 + 건너뜀 + 못 올림이 훑은 항목 수와 맞는지 보인다.
 */
async function uploadAfterCompare(ctx: UploadContext): Promise<number> {
  const { server, prompt, comparison } = ctx;
  const fresh = comparison.matched.filter((m) => m.verdict === "new");
  const newFolders = comparison.folders.filter((f) => f.id === null).length;
  if (fresh.length > 0) {
    if (!(await confirmUpload(prompt, server, { photos: fresh.length, bytes: comparison.newBytes, newFolders }))) return 1;
    console.log(SLEEP_NOTICE);
  } else {
    console.log("새로 올릴 사진이 없어요.");
  }

  const exif = openExifReader();
  let thumbs: Thumbnailer | undefined;
  let stopRequested = false;
  const onInterrupt = () => {
    if (stopRequested) {
      console.error("\n바로 멈췄어요. 보고서는 남기지 못했어요. 같은 명령을 다시 실행하면 서버와 견줘 남은 것만 올려요");
      console.log(sessionNotice(server));
      process.exit(130);
    }
    stopRequested = true;
    console.error("\n지금 올리는 사진까지 마치고 멈춰요. 바로 멈추려면 Ctrl+C를 한 번 더 눌러 주세요");
  };
  ctx.releaseInterrupt();
  process.on("SIGINT", onInterrupt);
  try {
    if (fresh.length > 0 && !(await exifReady(exif))) return 1;
    thumbs = openThumbnailer({ exif });
    const startedAt = Date.now();
    if (fresh.length > 0) console.log("\n올리는 중");
    const run = await runUpload({
      comparison,
      client: ctx.client,
      renew: async () => {
        const next = await login(server, prompt);
        if (next !== null) ctx.setClient(next);
        return next;
      },
      thumbs,
      source: diskSource,
      readStream,
      stopRequested: () => stopRequested,
      ...(FAST_RETRY_FOR_TESTS ? { retryDelayMs: () => 20 } : {}),
      onProgress: (p) => {
        if (p.done === p.total || Date.now() - lastProgressAt >= 3_000) {
          lastProgressAt = Date.now();
          console.log(progressLine(p, startedAt));
        }
      },
    });
    const final = account(comparison, run);
    const summary = finalSummary(final, `서버: ${KIND_LABEL[server.kind]}  ${server.base}`);
    const at = stamp();
    const files = await writeReportFiles(hostPath, ctx.root, ctx.reports, [
      [`올리기-${at}.txt`, `${summary}\n`],
      [`올리기-파일-${at}.csv`, csv(finalRows(final))],
    ]);
    console.log(`\n${summary}\n`);
    console.log("자세한 목록:");
    for (const file of files) console.log(`  ${file}`);
    return final.halt === null && final.retryable === 0 ? 0 : 1;
  } finally {
    process.off("SIGINT", onInterrupt);
    await thumbs?.close();
    await exif.close();
  }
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
  if (command === "make-sample") return makeSample(folder);
  if (command === "compare" || command === "upload" || command === "verify") {
    const server = option(rest, "--server", "");
    if (server === undefined || server === "") {
      console.error(USAGE);
      return 2;
    }
    return compareCommand(folder, reportDir, server, command);
  }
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
