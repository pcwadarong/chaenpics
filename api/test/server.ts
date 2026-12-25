import { afterAll, afterEach, beforeEach } from "vitest";
import { createTestHarness } from "wrangler";
import { seedDatabase } from "../seed/library.ts";
import type { Env } from "../src/env.ts";

/** 테스트는 R2에 목데이터를 직접 넣고 읽는다. */
type TestEnv = Omit<Env, "BUCKET"> & { BUCKET: R2Bucket };

export type Json = Record<string, any>;

/**
 * 테스트마다 빈 DB와 R2에서 시작해 마이그레이션과 시드를 넣는다. `seed`를 끄면 실제 DB의 첫 실행과 같다.
 * `wrangler dev`와 같은 로컬 서버를 쓴다. 서명된 주소까지 실제로 요청해 볼 수 있다. `secrets`는 시험에서만 쓰는 가짜 값이다.
 */
export function useServer({ seed = true, secrets }: { seed?: boolean; secrets?: Record<string, string> } = {}) {
  const harness = createTestHarness({ workers: [{ configPath: "./wrangler.jsonc", secrets }] });
  beforeEach(async () => {
    await harness.listen();
    const worker = harness.getWorker<TestEnv>();
    await worker.applyD1Migrations("DB");
    if (!seed) return;
    const { DB } = await worker.getEnv();
    await seedDatabase(DB);
  });
  afterEach(() => harness.reset());
  afterAll(() => harness.close());

  const request = async (method: string, path: string, body?: unknown): Promise<{ status: number; body: any }> => {
    const response = await harness.fetch(path, {
      method,
      headers: { "content-type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: response.status, body: await response.json() };
  };

  return {
    env: () => harness.getWorker<TestEnv>().getEnv(),
    fetch: harness.fetch,
    request,
    /** 나눠 주는 목록을 앱처럼 끝까지 받는다. `between`은 장과 장 사이에 실행한다. */
    async readAll(path: string, between: (page: number) => Promise<unknown> = async () => {}) {
      const pages: Json[][] = [];
      let cursor: string | null = null;
      do {
        if (cursor !== null) await between(pages.length);
        const query: string = cursor === null ? "" : `?${new URLSearchParams({ cursor })}`;
        const { status, body } = await request("GET", path + query);
        if (status !== 200) return { status, error: body.error, pages };
        pages.push(body.items);
        cursor = body.next_cursor;
      } while (cursor !== null);
      return { status: 200, pages };
    },
  };
}
