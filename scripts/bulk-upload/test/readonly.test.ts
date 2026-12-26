/**
 * 원본 폴더에는 아무것도 쓰지 않는다(AGENTS.md 0-4). 세 가지로 본다.
 * 1. 원본을 읽기 전용으로 잠그고 실제 디스크로 계획을 만들어도 끝까지 돈다.
 * 2. 계획 전후로 이름, 크기, 고친 시각, 권한, 내용이 하나도 바뀌지 않는다.
 * 3. 보고서 말고는 파일에 쓰는 API를 가져다 쓰지 않는다.
 */
import { createHash } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { chmod, lstat, mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { makePlan } from "../src/plan.ts";
import { diskSource } from "../src/source.ts";
import { heic, jpeg } from "./fakeSource.ts";

/** 경로마다 종류, 크기, 고친 시각, 권한, 내용 해시. 읽은 시각(atime)은 읽기만 해도 바뀔 수 있어 빼고 본다. */
async function snapshot(root: string): Promise<Record<string, string>> {
  const result: Record<string, string> = {};
  const walk = async (dir: string) => {
    for (const name of (await readdir(dir)).sort()) {
      const full = path.join(dir, name);
      const info = await lstat(full);
      const relative = path.relative(root, full);
      const base = `${info.mode.toString(8)} ${info.size} ${info.mtimeMs}`;
      if (info.isSymbolicLink()) result[relative] = `link ${base}`;
      else if (info.isDirectory()) {
        result[relative] = `dir ${base}`;
        await walk(full);
      } else result[relative] = `file ${base} ${createHash("sha256").update(await readFile(full)).digest("hex")}`;
    }
  };
  const top = await lstat(root);
  result["."] = `dir ${top.mode.toString(8)} ${top.size} ${top.mtimeMs}`;
  await walk(root);
  return result;
}

describe.skipIf(process.platform === "win32")("실제 디스크에서 원본을 바꾸지 않는다", () => {
  let base: string;
  let root: string;

  beforeAll(async () => {
    base = await mkdtemp(path.join(tmpdir(), "bulk-readonly-"));
    root = path.join(base, "사진");
    await mkdir(path.join(root, "여행", "제주"), { recursive: true });
    await writeFile(path.join(root, "IMG_1.JPG"), jpeg("1"));
    await writeFile(path.join(root, "여행", "제주", "IMG_2.HEIC"), heic("2"));
    await writeFile(path.join(root, "여행", "IMG_1 복사본.JPG"), jpeg("1"));
    await writeFile(path.join(root, "여행", "IMG_2.AAE"), "<plist/>");
    await writeFile(path.join(root, "빈.jpg"), "");
    await symlink(path.join(root, "여행"), path.join(root, "바로 가기"));
    // 파일은 0444, 폴더는 0555. 쓰려고 하면 EACCES가 난다.
    const makeReadOnly = async (dir: string) => {
      for (const entry of await readdir(dir, { withFileTypes: true })) {
        const full = path.join(dir, entry.name);
        if (entry.isSymbolicLink()) continue;
        if (entry.isDirectory()) await makeReadOnly(full);
        else await chmod(full, 0o444);
      }
      await chmod(dir, 0o555);
    };
    await makeReadOnly(root);
  });

  afterAll(async () => {
    const unlock = async (dir: string) => {
      await chmod(dir, 0o755);
      for (const entry of await readdir(dir, { withFileTypes: true })) {
        if (entry.isDirectory() && !entry.isSymbolicLink()) await unlock(path.join(dir, entry.name));
      }
    };
    await unlock(root);
    await rm(base, { recursive: true, force: true });
  });

  it("잠근 폴더를 끝까지 훑고, 전후로 아무것도 바뀌지 않는다", async () => {
    const before = await snapshot(root);
    const plan = await makePlan(root, { path, source: diskSource });
    expect(await snapshot(root)).toEqual(before);

    const status = Object.fromEntries(plan.outcomes.map((o) => [path.relative(root, o.path), o.status]));
    expect(status).toEqual({
      "IMG_1.JPG": "upload",
      "바로 가기": "unfollowed",
      "빈.jpg": "rejected",
      [path.join("여행", "IMG_1 복사본.JPG")]: "duplicate",
      [path.join("여행", "IMG_2.AAE")]: "skipped",
      [path.join("여행", "제주", "IMG_2.HEIC")]: "upload",
    });
  });
});

describe("쓰기 API를 가져다 쓰지 않는다", () => {
  const sourceDir = new URL("../src/", import.meta.url);
  const files = [
    ...readdirSync(sourceDir)
      .filter((name) => name.endsWith(".ts") && name !== "report.ts")
      .map((name) => new URL(name, sourceDir)),
    new URL("../bulk.ts", import.meta.url),
    new URL("../../../web/src/upload/format.ts", import.meta.url),
  ];
  /** 원본을 읽는 데 필요한 것만. 이 목록을 넓히려면 그 API가 쓰지 않는다는 걸 먼저 확인한다. */
  const ALLOWED_FS = new Set(["constants", "open", "readdir", "readlink", "realpath", "stat"]);

  it.each(files.map((url) => [path.basename(url.pathname), url] as const))("%s", (_, url) => {
    const code = readFileSync(url, "utf8");
    for (const match of code.matchAll(/import\s+([^;]+?)\s+from\s+"(?:node:)?fs(?:\/promises)?"/g)) {
      const clause = match[1]!;
      // `import fs from` 이나 `import * as fs from`은 무엇이든 부를 수 있어 막는다.
      expect(clause.trim().startsWith("{"), `${clause}`).toBe(true);
      const names = clause.replace(/[{}]/g, "").split(",").map((name) => name.trim().replace(/^type\s+/, "")).filter(Boolean);
      for (const name of names) expect(ALLOWED_FS, name).toContain(name);
    }
    // `import("node:fs")`나 `require`로 돌아가는 길도 막는다.
    expect(code).not.toMatch(/import\(\s*["'](?:node:)?fs|require\(|O_WRONLY|O_RDWR|O_CREAT|O_APPEND|O_TRUNC|createWriteStream/);
    for (const call of code.matchAll(/\bopen\(([^)]*)\)/g)) expect(call[1]).toContain("O_RDONLY");
  });

  it("보고서만 파일을 쓰고, 원본 안이면 쓰기 전에 멈춘다", () => {
    const report = readFileSync(new URL("../src/report.ts", import.meta.url), "utf8");
    const guard = report.indexOf("await reportInsideRoot(p, plan.root, reportDir)");
    expect(guard).toBeGreaterThan(0);
    expect(guard).toBeLessThan(report.indexOf("await mkdir("));
  });
});
