// 맥의 백업 폴더가 서버의 사진 목록과 맞는지 본다. 디스크와 서버 어느 쪽에도 쓰지 않는다.
// 서버에는 GET만 보내고, 디스크의 파일은 읽기만 한다. 결과는 표준 출력으로만 낸다.
//
// 쓰는 법과 결과 읽는 법은 docs/BACKUP.md에 있다. 실제 주소와 경로는 레포에 적지 않고 환경 변수로 받는다.
//   CHAENPICS_BACKUP_DEST   확인할 백업 폴더. scripts/backup.sh가 채운 곳이나, 거기서 되살려 복사한 폴더
//   CHAENPICS_API_URL       사진 목록을 읽을 서버. 웹 주소면 끝에 /api를 붙인다. 로컬 서버는 로그인 없이 읽는다
//   CHAENPICS_WEB_SESSION   배포한 서버만. 웹에 로그인한 브라우저의 __Host-session 쿠키 값
//
// 끝나는 값: 0 맞음, 1 문제가 있거나 끝까지 보지 못함, 2 환경 변수나 인자가 틀림.
import { createHash } from "node:crypto";
import { createReadStream, type Dirent } from "node:fs";
import { lstat, readdir } from "node:fs/promises";
import { join } from "node:path";
import {
  CHECKED_PREFIXES,
  compareBackup,
  type DiskFile,
  expectedFiles,
  formatReport,
  hasProblems,
  type ServerPhoto,
} from "./backup-compare.ts";

function fail(message: string, code: 1 | 2): never {
  console.error(message);
  process.exit(code);
}

if (process.argv.length > 2) {
  fail("사용법: node scripts/verify-backup.ts\n  인자는 받지 않아요. 환경 변수는 docs/BACKUP.md를 봐 주세요.", 2);
}

const dest = process.env.CHAENPICS_BACKUP_DEST ?? "";
const apiUrl = (process.env.CHAENPICS_API_URL ?? "").replace(/\/+$/, "");
const session = process.env.CHAENPICS_WEB_SESSION ?? "";
const missing = [dest ? null : "CHAENPICS_BACKUP_DEST", apiUrl ? null : "CHAENPICS_API_URL"].filter((name) => name !== null);
if (missing.length > 0) fail(`환경 변수를 채워 주세요: ${missing.join(" ")}`, 2);

let server: URL;
try {
  server = new URL(apiUrl);
} catch {
  fail(`CHAENPICS_API_URL이 주소 모양이 아니에요: ${apiUrl}`, 2);
}
const LOCAL_HOSTS = ["localhost", "127.0.0.1", "[::1]"];
// 쿠키는 로그인 그 자체라, 평문으로 다른 곳에 흘리지 않는다.
if (session && server.protocol !== "https:" && !LOCAL_HOSTS.includes(server.hostname)) {
  fail("세션 쿠키는 https 주소로만 보내요. CHAENPICS_API_URL을 https로 적어 주세요.", 2);
}

// 외장 디스크가 빠져 있으면 /Volumes 아래의 경로가 없다. 빈 폴더처럼 다루면 전부 빠졌다고만 나와 원인이 가려진다.
const destStat = await lstat(dest).catch(() => null);
if (!destStat?.isDirectory()) fail(`백업 폴더가 없어요: ${dest}\n외장 디스크가 연결됐는지 확인해 주세요.`, 1);

type Page = { items: ServerPhoto[]; next_cursor: string | null; revision: string };

/** 목록 하나를 끝까지 읽는다. 쿠키는 보내기만 하고, 서버가 갱신해 준 쿠키는 받지 않는다. */
async function readList(path: string, revisions: Set<string>): Promise<ServerPhoto[]> {
  const photos: ServerPhoto[] = [];
  let cursor: string | null = null;
  do {
    const url = new URL(`${apiUrl}${path}`);
    if (cursor !== null) url.searchParams.set("cursor", cursor);
    const response = await fetch(url, {
      method: "GET",
      headers: session ? { cookie: `__Host-session=${session}` } : {},
      redirect: "error",
    }).catch((error: Error) => fail(`서버에 닿지 못했어요(${error.name}). CHAENPICS_API_URL과 서버가 켜졌는지 봐 주세요.`, 1));
    if (!response.ok) {
      const body = await response.text().catch(() => "");
      const hint =
        response.status === 401
          ? "\n로그인이 필요해요. 웹에 다시 로그인한 뒤 CHAENPICS_WEB_SESSION을 새 값으로 넣어 주세요(docs/BACKUP.md)."
          : "";
      fail(`서버가 ${path} 목록을 주지 않았어요: ${response.status} ${body.slice(0, 200)}${hint}`, 1);
    }
    const page = (await response.json()) as Page;
    photos.push(...page.items);
    revisions.add(page.revision);
    cursor = page.next_cursor;
  } while (cursor !== null);
  return photos;
}

/** 백업 폴더 아래의 파일을 모두 읽어 크기와 해시를 잰다. 이름이 .으로 시작하는 파일(.DS_Store, 외장 디스크의 ._ 파일)은 맥이 만든 것이라 건너뛴다. */
async function readDisk(): Promise<{ files: DiskFile[]; absent: string[]; skipped: number }> {
  const files: DiskFile[] = [];
  const absent: string[] = [];
  let skipped = 0;
  const walk = async (dir: string, keyPrefix: string) => {
    const entries: Dirent[] = await readdir(dir, { withFileTypes: true });
    for (const entry of entries) {
      const path = join(dir, entry.name);
      const key = `${keyPrefix}/${entry.name}`;
      if (entry.name.startsWith(".")) skipped += 1;
      else if (entry.isDirectory()) await walk(path, key);
      else if (entry.isFile()) {
        files.push({ key, ...(await measure(path)) });
        if (files.length % 500 === 0) console.error(`  ${files.length}개 읽음`);
      } else skipped += 1; // 링크 같은 것. 백업이 만드는 모양이 아니다
    }
  };
  for (const prefix of CHECKED_PREFIXES) {
    const dir = join(dest, prefix);
    const stat = await lstat(dir).catch(() => null);
    if (stat?.isDirectory()) await walk(dir, prefix);
    else absent.push(prefix);
  }
  return { files, absent, skipped };
}

async function measure(path: string): Promise<{ bytes: number; sha256: string }> {
  const hash = createHash("sha256");
  let bytes = 0;
  for await (const chunk of createReadStream(path, { flags: "r" }) as AsyncIterable<Buffer>) {
    hash.update(chunk);
    bytes += chunk.length;
  }
  return { bytes, sha256: hash.digest("hex") };
}

console.error("서버의 사진 목록을 읽어요.");
// 휴지통 사진도 완전히 지우기 전까지는 R2에 있어 백업에 있어야 한다.
const revisions = new Set<string>();
const photos = [...(await readList("/photos", revisions)), ...(await readList("/photos/trash", revisions))];
// 읽는 사이 사진이 휴지통으로 옮겨지면 두 목록 어디에서도 못 보고 지나갈 수 있다. 그때는 결과를 믿지 않고 다시 읽게 한다.
if (revisions.size > 1) fail("목록을 읽는 사이에 서버의 사진이 바뀌었어요. 앱과 웹을 잠시 쓰지 않고 다시 실행해 주세요.", 1);

console.error(`사진 ${photos.length}장. 백업 폴더의 파일을 읽어 해시를 재요. 디스크가 느리면 오래 걸려요.`);
const disk = await readDisk();

const report = compareBackup(expectedFiles(photos), disk.files);
console.log(formatReport(report));
for (const prefix of disk.absent) console.log(`백업 폴더에 ${prefix}/ 폴더가 없어요. CHAENPICS_BACKUP_DEST가 backup.sh의 것과 같은지 봐 주세요.`);
if (disk.skipped > 0) console.log(`맥이 만든 숨김 파일과 링크 ${disk.skipped}개는 보지 않았어요.`);
process.exit(hasProblems(report) ? 1 : 0);
