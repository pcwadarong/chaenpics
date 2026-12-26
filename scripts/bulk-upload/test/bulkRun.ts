/**
 * `node bulk.ts`를 실제 프로세스로 띄우는 시험 도구. 견주기 시험 둘(가짜 API, 로컬 wrangler dev)이 같이 쓴다.
 */
import { spawn } from "node:child_process";
import { readdir, readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const BULK = fileURLToPath(new URL("../bulk.ts", import.meta.url));

export type Run = { code: number | null; stdout: string; stderr: string };

/**
 * bulk.ts를 띄워 `input`을 표준 입력으로 넣는다. 터미널이 아니라 시험용 환경 변수를 켜야 붙여 넣기가 한 줄씩 읽힌다.
 * `env`에서 그 변수를 빈 값으로 주면 실제 실행처럼 거절된다.
 */
export function runBulk(
  args: string[],
  input: string,
  env: Record<string, string>,
  /** 출력이 올 때마다 부른다. 특정 글이 나온 뒤 신호를 보내는 시험에 쓴다. */
  onStdout?: (stdout: string, child: ReturnType<typeof spawn>) => void,
): Promise<Run> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [BULK, ...args], { env: { ...process.env, CHAENPICS_BULK_PIPED_INPUT_FOR_TESTS: "1", ...env }, stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (chunk) => {
      stdout += chunk;
      onStdout?.(stdout, child);
    });
    child.stderr.on("data", (chunk) => (stderr += chunk));
    child.on("error", reject);
    child.on("close", (code) => resolve({ code, stdout, stderr }));
    child.stdin.end(input);
  });
}

/** 폴더 아래 모든 파일의 내용. 심은 값을 찾는 데 쓴다. */
export async function allFiles(dir: string): Promise<Map<string, string>> {
  const files = new Map<string, string>();
  const walk = async (current: string) => {
    for (const entry of await readdir(current, { withFileTypes: true })) {
      const full = path.join(current, entry.name);
      if (entry.isDirectory()) await walk(full);
      else if (entry.isFile()) files.set(full, (await readFile(full)).toString("latin1") + (await readFile(full, "utf8")));
    }
  };
  await walk(dir);
  return files;
}

/** 작은 실제 JPEG 끝에 글자를 붙여 내용(SHA-256)만 다른 사진을 만든다. exiftool이 그대로 읽는다. */
export async function fakeJpeg(tag: string): Promise<Buffer> {
  const tiny = await readFile(new URL("./fixtures/tiny.jpg", import.meta.url));
  return Buffer.concat([tiny, Buffer.from(tag)]);
}

