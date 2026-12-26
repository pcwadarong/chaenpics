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


/** 화면에 `when`이 나오면 `before`를 하고 `send`를 표준 입력으로 넣는다. `signal`이면 그 신호를 보낸다. */
export type Step = { when: string; send?: string; signal?: NodeJS.Signals; before?: () => Promise<void> };

/**
 * bulk.ts를 띄워 화면을 보며 차례로 답한다. 확인 질문 사이에 파일을 바꾸거나 Ctrl+C(SIGINT)를 보내는 시험에 쓴다.
 * 단계가 모두 끝나면 표준 입력을 닫는다. 기다리던 글이 끝내 나오지 않으면 `limitMs` 뒤에 그 프로세스를 끈다(남지 않게).
 */
export function runBulkSteps(args: string[], steps: Step[], env: Record<string, string>, limitMs = 170_000): Promise<Run> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [BULK, ...args], { env: { ...process.env, CHAENPICS_BULK_PIPED_INPUT_FOR_TESTS: "1", ...env }, stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    /** 두 출력을 온 차례대로 이은 것. 어디까지 봤는지(`seen`)는 여기서 센다. */
    let all = "";
    let seen = 0;
    let busy = false;
    const pending = [...steps];
    const advance = async () => {
      if (busy) return;
      busy = true;
      try {
        while (pending.length > 0 && all.indexOf(pending[0]!.when, seen) >= 0) {
          const step = pending.shift()!;
          seen = all.indexOf(step.when, seen) + step.when.length;
          await step.before?.();
          if (step.send !== undefined) child.stdin.write(step.send);
          if (step.signal !== undefined) child.kill(step.signal);
        }
        if (pending.length === 0) child.stdin.end();
      } finally {
        busy = false;
      }
    };
    child.stdout.on("data", (chunk) => {
      stdout += chunk;
      all += chunk;
      void advance();
    });
    child.stderr.on("data", (chunk) => {
      stderr += chunk;
      all += chunk;
      void advance();
    });
    const timer = setTimeout(() => {
      stderr += `\n[시험] ${limitMs}ms 안에 끝나지 않아 껐어요. 기다리던 글: ${pending[0]?.when ?? "(없음)"}`;
      child.kill("SIGKILL");
    }, limitMs);
    child.on("error", reject);
    child.on("close", (code) => {
      clearTimeout(timer);
      resolve({ code, stdout, stderr });
    });
    void advance();
  });
}
