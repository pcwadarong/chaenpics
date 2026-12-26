import { mkdir, mkdtemp, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { makePlan } from "../src/plan.ts";
import { filesCsv, foldersCsv, reportInsideRoot, summarize, writeReport } from "../src/report.ts";
import { rootProblem } from "../src/source.ts";
import { fakeSource, jpeg, ROOT, webm } from "./fakeSource.ts";

const p = path.win32;
const planOf = () =>
  makePlan(ROOT, {
    path: p,
    source: fakeSource({
      "=HYPERLINK(1)\\b.jpg": jpeg("formula"),
      "여행\\제주\\a.jpg": jpeg("a"),
      "간직\\a.jpg": jpeg("a"),
      "화면.webm": webm(),
      "Thumbs.db": new Uint8Array([1]),
      "$RECYCLE.BIN\\a.jpg": jpeg("bin"),
      "OneDrive": "cloud",
      "링크": "link",
      "받은 편지함\\c.jpg": jpeg("c"),
    }),
  });

describe("요약", () => {
  it("올릴 것, 만들 폴더, 같은 사진, 못 올림을 이유별로 센다", async () => {
    const text = summarize(await planOf());
    expect(text).toContain("올릴 것        3개");
    expect(text).toContain("만들 폴더       2개   가장 깊은 곳 1단계");
    expect(text).toContain("같은 사진, 건너뜀 1개");
    expect(text).toContain("못 올림 1개\n    WEBM는 앱에서 열 수 없어요 1");
    expect(text).toContain("사진 아님, 건너뜀 1개\n    숨김·시스템 파일 1");
    expect(text).toContain("받은 편지함으로 합친 폴더 2곳");
  });

  it("따라가지 않은 것은 사진 아님과 따로, 맨 위에 할 일과 함께 보인다", async () => {
    const text = summarize(await planOf());
    const lines = text.split("\n");
    expect(lines[2]).toBe("!! 따라가지 않음 2개, 사진이 있을 수 있어요");
    expect(text).toContain("클라우드 파일이나 특수 항목(OneDrive 같은 곳) 1");
    expect(text).toContain("    링크 1");
    expect(text).toContain("PC에 내려받은 일반 폴더로 옮긴 뒤");
  });

  it("폴더째 건너뛴 것은 폴더 수로 따로 세고, 합계 줄이 항목 수와 맞는다", async () => {
    const plan = await planOf();
    const text = summarize(plan);
    expect(text).toContain("사진 아님, 건너뜀(폴더째) 폴더 1개, 안의 파일은 세지 않음\n    숨김·시스템 폴더 1");
    expect(text).toContain(`합계: 훑은 항목 ${plan.outcomes.length}개 = 올림 3 + 같은 사진 1 + 못 올림 1 + 사진 아님 2 + 따라가지 않음 2`);
    expect(3 + 1 + 1 + 2 + 2).toBe(plan.outcomes.length);
  });
});

describe("CSV", () => {
  it("엑셀이 한글을 읽게 BOM을 붙이고, 수식으로 시작하는 칸은 글자로 둔다", async () => {
    const csv = filesCsv(await planOf());
    expect(csv.startsWith("\uFEFF결과,컴퓨터 경로,")).toBe(true);
    // 컴퓨터 경로는 드라이브 글자로 시작해 안전하고, 앱 폴더 칸이 `=`로 시작한다.
    expect(csv).toContain(",'=HYPERLINK(1),");
    expect(csv).not.toMatch(/,=HYPERLINK/);
    expect(csv).toContain(`같은 사진: ${p.join(ROOT, "간직\\a.jpg")}`);
  });

  it("폴더 목록은 위에서부터, 출처 폴더와 함께", async () => {
    const csv = foldersCsv(await planOf());
    const rows = csv.split("\r\n").slice(1, -1);
    expect(rows).toEqual([
      `받은 편지함(이미 있음),1,${ROOT} | ${p.join(ROOT, "받은 편지함")}`,
      `'=HYPERLINK(1),1,${p.join(ROOT, "=HYPERLINK(1)")}`,
      `간직,1,${p.join(ROOT, "간직")}`,
    ]);
  });
});

describe("보고서 쓰기", () => {
  let dir: string | undefined;
  afterEach(async () => {
    if (dir !== undefined) await rm(dir, { recursive: true, force: true });
  });

  it("고른 사진 폴더 안이면 아무것도 쓰지 않고 멈춘다 (윈도우, 대소문자 달라도)", async () => {
    const plan = await planOf();
    await expect(writeReport(p, plan, "d:\\사진\\보고서", "x")).rejects.toThrow("원본 폴더에는 쓰지 않아요");
    await expect(writeReport(p, plan, ROOT, "x")).rejects.toThrow("원본 폴더에는 쓰지 않아요");
  });

  it("밖이면 세 파일을 쓰고, 같은 이름이 있으면 덮지 않는다", async () => {
    dir = await mkdtemp(path.join(tmpdir(), "bulk-report-"));
    const plan = { ...(await planOf()), root: path.join(dir, "원본") };
    const files = await writeReport(path, plan, path.join(dir, "보고서"), "20261226-090000");
    expect((await readdir(path.join(dir, "보고서"))).sort()).toEqual(["파일-20261226-090000.csv", "폴더-20261226-090000.csv", "요약-20261226-090000.txt"].sort());
    expect(await readFile(files[2]!, "utf8")).toContain("올릴 것");
    await expect(writeReport(path, plan, path.join(dir, "보고서"), "20261226-090000")).rejects.toThrow(/EEXIST/);
  });
});

describe.skipIf(process.platform === "win32")("링크를 푼 실제 경로로 본다", () => {
  let dir: string;
  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("보고서 폴더가 원본을 가리키는 링크를 거치면 원본 안으로 본다", async () => {
    dir = await mkdtemp(path.join(tmpdir(), "bulk-real-"));
    const root = path.join(dir, "사진");
    await mkdir(root);
    await symlink(root, path.join(dir, "바로 가기"));
    expect(await reportInsideRoot(path, root, path.join(dir, "바로 가기", "보고서"))).toBe(true);
    expect(await reportInsideRoot(path, root, path.join(dir, "보고서"))).toBe(false);
    const plan = { ...(await planOf()), root };
    await expect(writeReport(path, plan, path.join(dir, "바로 가기", "보고서"), "x")).rejects.toThrow("원본 폴더에는 쓰지 않아요");
    expect(await readdir(root)).toEqual([]);
  });

  it("고른 폴더 자체가 링크여도 실제 폴더 안의 보고서 폴더를 막는다", async () => {
    dir = await mkdtemp(path.join(tmpdir(), "bulk-real-"));
    const real = path.join(dir, "실제");
    await mkdir(real);
    await symlink(real, path.join(dir, "고른 곳"));
    expect(await reportInsideRoot(path, path.join(dir, "고른 곳"), path.join(real, "보고서", "아래"))).toBe(true);
  });
});

describe("rootProblem: 훑기 전에 고른 폴더를 본다", () => {
  let dir: string;
  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("없는 경로와 파일은 이유를 주고, 폴더는 통과한다", async () => {
    dir = await mkdtemp(path.join(tmpdir(), "bulk-root-"));
    await writeFile(path.join(dir, "a.jpg"), "x");
    expect(await rootProblem(path.join(dir, "없음"))).toContain("폴더를 찾지 못했어요");
    expect(await rootProblem(path.join(dir, "a.jpg"))).toContain("폴더가 아니라 파일이에요");
    expect(await rootProblem(dir)).toBeNull();
  });
});
