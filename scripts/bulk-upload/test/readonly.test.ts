/**
 * 원본 폴더에는 아무것도 쓰지 않는다(AGENTS.md 0-4). 세 가지로 본다.
 * 1. 원본을 읽기 전용으로 잠그고 실제 디스크로 계획을 만들어도 끝까지 돈다.
 * 2. 계획 전후로 이름, 크기, 고친 시각, 권한, 내용이 하나도 바뀌지 않는다.
 * 3. 보고서 말고는 파일에 쓰는 API를 가져다 쓰지 않는다.
 * 사진 정보를 읽는 exiftool은 쓰기도 할 수 있는 도구라 따로 본다.
 * 4. 실제 exiftool, ffprobe로 잠근 폴더를 읽어도 전후로 아무것도 바뀌지 않고, 원본 옆에 임시 파일이 생기지 않는다.
 * 5. exiftool이 받은 인자를 모두 기록해 읽기 인자뿐인지 보고, 쓰기 메서드를 부르는 코드가 없는지 본다.
 */
import { createHash } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { chmod, copyFile, lstat, mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { openExifReader, READ_ARGS } from "../src/exiftool.ts";
import { ffprobe } from "../src/ffprobe.ts";
import { describePlan } from "../src/metadata.ts";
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
    // exiftool, ffprobe가 실제로 여는 작은 가짜 사진. 이름이 `-`로 시작하면 인자로 읽힐 수 있는 자리라 넣는다.
    const fixture = (name: string) => new URL(`./fixtures/${name}`, import.meta.url);
    await copyFile(fixture("tiny.jpg"), path.join(root, "여행", "-overwrite_original 사진.jpg"));
    await copyFile(fixture("tiny.heic"), path.join(root, "여행", "IMG_3.HEIC"));
    await copyFile(fixture("rot.mov"), path.join(root, "여행", "IMG_3.MOV"));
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
      [path.join("여행", "-overwrite_original 사진.jpg")]: "upload",
      [path.join("여행", "IMG_3.HEIC")]: "upload",
      [path.join("여행", "IMG_3.MOV")]: "upload",
    });
  });

  it("실제 exiftool, ffprobe로 사진 정보를 읽어도 원본과 폴더가 그대로다", async () => {
    const before = await snapshot(root);
    const exif = openExifReader();
    try {
      const plan = await describePlan(await makePlan(root, { path, source: diskSource }), { path, source: diskSource, exif, probe: ffprobe() });
      const uploads = plan.outcomes.filter((o) => o.status === "upload" && o.meta !== undefined).map((o) => path.relative(root, o.path)).sort();
      expect(uploads).toEqual([path.join("여행", "-overwrite_original 사진.jpg"), path.join("여행", "IMG_3.HEIC"), path.join("여행", "IMG_3.MOV")].sort());
    } finally {
      await exif.close();
    }
    // 원본 옆에 임시 파일(`*_exiftool_tmp`)이 생겼다면 목록이 달라진다.
    expect(await snapshot(root)).toEqual(before);
  }, 60_000);
});

describe("exiftool에는 읽는 인자만 넘긴다", () => {
  /** 파일 경로 말고 exiftool-vendored가 붙이는 인자. 이 목록을 넓히려면 그 인자가 쓰지 않는다는 걸 먼저 확인한다. */
  const ALLOWED_ARGS = new Set(["-ver", "-json", "-all", "-use", "MWG", "-ignoreMinorErrors", "-charset", "filename=utf8", "struct=1", "keepUTCTime", ...READ_ARGS]);
  /**
   * exiftool-vendored가 붙이는 `-api Filter=…`. 깨진 UTF-8 값을 출력에서 고치는 펄 식이고, 읽기에서는 내보내는 값만 바꾼다
   * (exiftool 문서 "Filter"). 이 모양 그대로일 때만 받는다.
   */
  const isUtf8Filter = (arg: string, before: string | undefined) =>
    before === "-api" && arg.startsWith("Filter=if (Image::ExifTool::IsUTF8(") && !/(open|unlink|rename|system|exec|`)/.test(arg);

  it("실제로 보낸 인자를 모두 기록해 본다", async () => {
    const dir = await mkdtemp(path.join(tmpdir(), "bulk-exifargs-"));
    const log = path.join(dir, "args.jsonl");
    await writeFile(log, "");
    const stub = new URL("./fixtures/fake-exiftool.mjs", import.meta.url);
    const exif = openExifReader({ exiftoolPath: process.execPath, exiftoolArgs: [fileURLToPath(stub), log, "-stay_open", "True", "-@", "-"] });
    const files = [path.join(dir, "-overwrite_original.jpg"), path.join(dir, "-Comment=x.jpg"), path.join(dir, "사진 이름.jpg")];
    try {
      await exif.version();
      for (const file of files) await exif.read(file);
      // 줄바꿈이 든 이름은 둘로 갈라져 쓰기 인자가 될 수 있어 exiftool에 보내지 않는다.
      await expect(exif.read(path.join(dir, "a.jpg\n-Comment=x"))).rejects.toThrow("줄바꿈");
    } finally {
      await exif.close();
    }
    const tasks = readFileSync(log, "utf8").trim().split("\n").map((line) => JSON.parse(line) as string[]);
    const reads = tasks.filter((args) => args[0] !== "-ver" && !(args.length === 1 && args[0] === "-stay_open"));
    expect(reads.length).toBeGreaterThanOrEqual(files.length);
    const fileOf = (args: string[]) => args[args.indexOf("-all") + 1]!;
    for (const args of reads) {
      // 파일 경로는 `-all` 뒤에 하나만 있고 절대 경로라 `-`로 시작하는 이름도 인자로 읽히지 않는다.
      const unknown = args.filter((arg, index) => !ALLOWED_ARGS.has(arg) && !/^-[A-Za-z*]+#$/.test(arg) && !isUtf8Filter(arg, args[index - 1]));
      expect(unknown).toEqual([fileOf(args)]);
      expect(path.isAbsolute(fileOf(args))).toBe(true);
    }
    expect(reads.map(fileOf)).toEqual(expect.arrayContaining(files));
    await rm(dir, { recursive: true, force: true });
  }, 30_000);

  it("exiftool을 띄우는 곳은 exiftool.ts 하나이고, 쓰기 메서드를 부르지 않는다", () => {
    const sourceDir = new URL("../src/", import.meta.url);
    for (const name of readdirSync(sourceDir).filter((file) => file.endsWith(".ts"))) {
      // 주석의 설명은 빼고 코드만 본다.
      const code = readFileSync(new URL(name, sourceDir), "utf8").replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
      expect(code, name).not.toMatch(/\.(write|editTags|deleteAllTags|extractThumbnail|extractPreview|extractJpgFromRaw|extractBinaryTag|extractBinaryTagToBuffer|rewriteAllTags|readRaw|enqueueTask)\(/);
      expect(code, name).not.toMatch(/overwrite_original|tagsFromFile|-delete_original|writeArgs/);
      if (name !== "exiftool.ts") expect(code, name).not.toMatch(/new ExifTool\(/);
    }
    // 정해 둔 읽기 인자에 값을 넣는 인자(`-TAG=`)가 없다. `-api 이름=값`은 설정이라 따로 본다.
    for (const [index, arg] of READ_ARGS.entries()) {
      if (READ_ARGS[index - 1] === "-api") expect(arg).toMatch(/^[A-Za-z]+=1$/);
      else expect(arg.includes("="), arg).toBe(false);
    }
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
