import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { getPlatformProxy } from "wrangler";
import type { SeedableBucket } from "../src/env.ts";
import { seedImages } from "./images.ts";
import { seedDatabase } from "./library.ts";

const API = join(import.meta.dirname, "..");

// 저장할 폴더만 고를 수 있다. 모르는 인자는 parseArgs가 거절한다.
const { "persist-to": persistTo } = parseArgs({ options: { "persist-to": { type: "string" } } }).values;
if (persistTo === "") throw new Error("--persist-to에 폴더를 적어야 한다.");

// 시드는 어떤 설정에서도 로컬에만 넣는다. remoteBindings를 끄면 wrangler.jsonc에 remote 바인딩이 생겨도 로컬을 쓴다.
const { env, dispose } = await getPlatformProxy<{ DB: D1Database; BUCKET: SeedableBucket }>({
  configPath: join(API, "wrangler.jsonc"),
  remoteBindings: false,
  // wrangler 명령의 --persist-to는 그 안의 v3 폴더를 쓴다.
  persist: { path: persistTo === undefined ? join(API, ".wrangler/state/v3") : join(resolve(persistTo), "v3") },
});
try {
  await seedDatabase(env.DB);
  console.log("목데이터를 로컬 DB에 넣었다.");
  console.log(`단색 이미지와 동영상 ${await seedImages(env.BUCKET)}개를 로컬 R2에 넣었다.`);
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  process.exitCode = 1;
} finally {
  await dispose();
}
