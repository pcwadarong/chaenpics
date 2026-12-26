import { afterEach, describe, expect, it, vi } from "vitest";
import type { Env } from "../src/env.ts";
import worker from "../src/index.ts";
import { useServer } from "./server.ts";

const server = useServer();
afterEach(() => vi.restoreAllMocks());

/**
 * 예약 실행의 세 단계와, 그 단계에서만 쓰는 SQL. 이 SQL이 오면 DB가 던져서 그 단계만 실패하게 한다.
 * 다른 단계가 같은 글자를 쓰게 되면 아래 "실패" 로그가 둘 이상 남아 시험이 깨진다.
 */
const STEPS = [
  { name: "휴지통 비우기", sql: /purge_/, done: /^휴지통 비우기: / },
  { name: "알림", sql: /FROM backup_runs/, done: /^알림: / },
  { name: "하루 메모 글 지우기", sql: /json_each\(c\.after_json, '\$\.memos'\)/, done: /^하루 메모 글 지우기: / },
] as const;

/** `failing`에 맞는 SQL을 만들면 던지는 DB를 단 env. */
async function envFailing(failing?: RegExp): Promise<Env> {
  const env = await server.env();
  return {
    ...env,
    DB: {
      prepare: (text: string) => {
        if (failing?.test(text)) throw new Error("db broke");
        return env.DB.prepare(text);
      },
      batch: (statements: D1PreparedStatement[]) => env.DB.batch(statements),
    } as D1Database,
  };
}

/** 예약 실행을 한 번 돌리고, 끝난 단계와 실패한 단계의 로그를 돌려준다. */
async function runScheduled(env: Env) {
  const logs: string[] = [];
  const errors: string[] = [];
  vi.spyOn(console, "log").mockImplementation((line: string) => void logs.push(line));
  vi.spyOn(console, "error").mockImplementation((line: string) => void errors.push(line));
  const result = await worker.scheduled({ scheduledTime: Date.now() } as ScheduledController, env).then(
    () => undefined,
    (error: unknown) => error,
  );
  const done = STEPS.filter((step) => logs.some((line) => step.done.test(line))).map((step) => step.name);
  return { result, done, errors };
}

describe("예약 실행", () => {
  it("모두 성공하면, 세 단계를 차례로 돌고 던지지 않아야 한다", async () => {
    const { result, done, errors } = await runScheduled(await envFailing());

    expect(result).toBeUndefined();
    expect(done).toEqual(["휴지통 비우기", "알림", "하루 메모 글 지우기"]);
    expect(errors).toEqual([]);
  });

  for (const failing of STEPS) {
    it(`${failing.name}가 실패하면, 나머지 두 단계는 돌고 그 실패를 던져야 한다`, async () => {
      const { result, done, errors } = await runScheduled(await envFailing(failing.sql));

      expect(result).toEqual(new Error("db broke"));
      expect(done).toEqual(STEPS.filter((step) => step !== failing).map((step) => step.name));
      expect(errors).toEqual([`${failing.name} 실패: db broke`]);
    });
  }
});
