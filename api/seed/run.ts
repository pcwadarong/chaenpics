import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { seedStatements } from "./library.ts";

// 뒤에 붙는 인자(--persist-to 등)로 원격을 고를 수 없게 --remote는 막는다.
const extraArgs = process.argv.slice(2);
if (extraArgs.includes("--remote")) throw new Error("시드는 로컬 DB에만 넣는다.");

const directory = mkdtempSync(join(tmpdir(), "chaenpics-seed-"));
const file = join(directory, "seed.sql");
writeFileSync(file, `${seedStatements().join(";\n")};\n`);

// 시드는 로컬에만 넣으므로 --local을 고정한다.
const { status } = spawnSync("wrangler", ["d1", "execute", "DB", "--local", "--file", file, ...extraArgs], {
  // 성공하면 INSERT마다 결과를 출력해서 버린다. 에러는 stderr로 나온다.
  stdio: ["ignore", "ignore", "inherit"],
});
rmSync(directory, { recursive: true });
if (status === 0) console.log("목데이터를 로컬 DB에 넣었다.");
process.exit(status ?? 1);
