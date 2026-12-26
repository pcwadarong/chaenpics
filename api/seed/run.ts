import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { getPlatformProxy } from "wrangler";
import { ENVIRONMENT_KEY, type SeedableBucket } from "../src/env.ts";
import { addIfAbsent, makeMockImages } from "./images.ts";
import { assertSeedable, seedDatabase } from "./library.ts";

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
  // 넣을 수 없으면 파일도 만들지 않는다. 파일을 먼저 넣고 DB를 넣으면 DB가 실패해도 쓰이지 않는 파일만 남는다.
  await assertSeedable(env.DB);
  const images = await makeMockImages(env.DB);
  const uploaded = await images.upload(env.BUCKET);
  await seedDatabase(env.DB, images.patches);
  console.log("목데이터를 로컬 DB에 넣었다.");
  console.log(`단색 이미지와 동영상 ${uploaded}개를 로컬 R2에 넣었다.`);
  // 휴지통 비우기가 견주는 환경 이름(src/jobs/purgeTrash.ts). 이미 있으면 두 쪽 다 그대로 둔다.
  await env.DB.prepare("INSERT INTO environment (id, name) SELECT 1, 'local' WHERE NOT EXISTS (SELECT 1 FROM environment)").run();
  await addIfAbsent(env.BUCKET, ENVIRONMENT_KEY, "local\n");
  console.log("환경 이름 local을 로컬 DB와 R2에 적었다(이미 있으면 그대로 뒀다).");
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  process.exitCode = 1;
} finally {
  await dispose();
}
