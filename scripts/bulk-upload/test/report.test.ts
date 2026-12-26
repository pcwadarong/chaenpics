import { mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { makePlan } from "../src/plan.ts";
import { filesCsv, foldersCsv, summarize, writeReport } from "../src/report.ts";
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
    }),
  });

describe("요약", () => {
  it("올릴 것, 만들 폴더, 같은 사진, 못 올림을 이유별로 센다", async () => {
    const text = summarize(await planOf());
    expect(text).toContain("올릴 것        2개");
    expect(text).toContain("만들 폴더       2개   가장 깊은 곳 1단계");
    expect(text).toContain("같은 사진, 건너뜀 1개");
    expect(text).toContain("못 올림          1개\n    WEBM는 앱에서 열 수 없어요 1");
    expect(text).toContain("사진 아님, 건너뜀 1개");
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
