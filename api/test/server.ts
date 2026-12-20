import { afterAll, afterEach, beforeEach } from "vitest";
import { createTestHarness } from "wrangler";
import { seedStatements } from "../seed/library.ts";
import type { Env } from "../src/env.ts";

/** 테스트는 R2에 목데이터를 직접 넣고 읽는다. */
type TestEnv = Omit<Env, "BUCKET"> & { BUCKET: R2Bucket };

export type Json = Record<string, any>;

/** `wrangler dev`와 같은 로컬 서버를 쓴다. 서명된 주소까지 실제로 요청해 볼 수 있다. */
const harness = createTestHarness({ workers: [{ configPath: "./wrangler.jsonc" }] });

/** 테스트마다 빈 DB와 R2에서 시작해 마이그레이션과 시드를 넣는다. `seed`를 끄면 실제 DB의 첫 실행과 같다. */
export function useServer({ seed = true } = {}) {
  beforeEach(async () => {
    await harness.listen();
    const worker = harness.getWorker<TestEnv>();
    await worker.applyD1Migrations("DB");
    if (!seed) return;
    const { DB } = await worker.getEnv();
    await DB.batch(seedStatements().map((sql) => DB.prepare(sql)));
  });
  afterEach(() => harness.reset());
  afterAll(() => harness.close());

  return {
    env: () => harness.getWorker<TestEnv>().getEnv(),
    fetch: harness.fetch,
    async request(method: string, path: string, body?: unknown): Promise<{ status: number; body: any }> {
      const response = await harness.fetch(path, {
        method,
        headers: { "content-type": "application/json" },
        body: body === undefined ? undefined : JSON.stringify(body),
      });
      return { status: response.status, body: await response.json() };
    },
  };
}
