import { createHash } from "node:crypto";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { MAX_FILE_BYTES, makePlan, type Outcome } from "../src/plan.ts";
import { fakeSource, type FakeNode, heic, jpeg, LINK_TARGET, ROOT, webm } from "./fakeSource.ts";

const p = path.win32;
const plan = (tree: Record<string, FakeNode>, root = ROOT) => makePlan(root, { path: p, source: fakeSource(tree, root) });
const find = (outcomes: Outcome[], relative: string) => {
  const found = outcomes.find((o) => o.path === p.join(ROOT, relative));
  if (found === undefined) throw new Error(`결과 없음: ${relative}`);
  return found;
};

describe("폴더 옮기기", () => {
  it("맨 위의 파일은 받은 편지함, 폴더는 그 이름 그대로 간다", async () => {
    const result = await plan({
      "IMG_1.JPG": jpeg("1"),
      "여행\\2024.10 제주\\IMG_2.HEIC": heic("2"),
    });
    expect(find(result.outcomes, "IMG_1.JPG")).toMatchObject({ status: "upload", folder: [] });
    expect(find(result.outcomes, "여행\\2024.10 제주\\IMG_2.HEIC")).toMatchObject({
      status: "upload",
      folder: ["여행", "2024.10 제주"],
      format: { mime: "image/heic" },
    });
    expect(result.folders.map((f) => [f.names, f.files])).toEqual([
      [["여행"], 0],
      [["여행", "2024.10 제주"], 1],
    ]);
  });

  it("맨 위의 받은 편지함 폴더는 받은 편지함으로 가고, 그 아래 폴더는 못 올린다", async () => {
    const result = await plan({
      "받은 편지함\\a.jpg": jpeg("a"),
      "받은 편지함\\더\\b.jpg": jpeg("b"),
    });
    expect(find(result.outcomes, "받은 편지함\\a.jpg")).toMatchObject({ status: "upload", folder: [] });
    expect(find(result.outcomes, "받은 편지함\\더\\b.jpg")).toMatchObject({
      status: "rejected",
      reason: "받은 편지함에는 하위 폴더를 만들 수 없어요",
    });
    expect(result.folders).toEqual([]);
  });

  it("맨 위 폴더와 받은 편지함 폴더(공백 변형 포함)는 받은 편지함으로 합쳐졌다고 남긴다", async () => {
    const result = await plan({
      "a.jpg": jpeg("a"),
      "받은 편지함\\b.jpg": jpeg("b"),
      "받은 편지함 \\c.jpg": jpeg("c"),
    });
    expect(result.outcomes.filter((o) => o.status === "upload").map((o) => o.status === "upload" && o.folder)).toEqual([[], [], []]);
    expect(result.inboxSources).toEqual([ROOT, p.join(ROOT, "받은 편지함"), p.join(ROOT, "받은 편지함 ")]);
  });

  it("앱이 쓸 수 없는 폴더 이름이면 그 아래 파일은 이유와 함께 못 올린다", async () => {
    const long = "가".repeat(101);
    const result = await plan({
      [`${long}\\a.jpg`]: jpeg("a"),
      "\u3000\u3000\\b.jpg": jpeg("b"),
      [`${"나".repeat(100)}\\c.jpg`]: jpeg("c"),
    });
    expect(find(result.outcomes, `${long}\\a.jpg`)).toMatchObject({ status: "rejected", reason: expect.stringContaining("100자를 넘어요") });
    expect(find(result.outcomes, "\u3000\u3000\\b.jpg")).toMatchObject({ status: "rejected", reason: expect.stringContaining("이름이 비어요") });
    expect(find(result.outcomes, `${"나".repeat(100)}\\c.jpg`)).toMatchObject({ status: "upload" });
  });

  it("자모가 풀린 이름(NFD)과 붙은 이름(NFC), 앞뒤 공백은 한 폴더로 합치고 출처를 둘 다 남긴다", async () => {
    const nfd = "제주".normalize("NFD");
    const result = await plan({
      [`${nfd}\\a.jpg`]: jpeg("a"),
      "제주\\b.jpg": jpeg("b"),
      " 제주 \\c.jpg": jpeg("c"),
    });
    expect(result.folders).toHaveLength(1);
    expect(result.folders[0]).toMatchObject({ names: ["제주"], files: 3 });
    expect(result.folders[0]!.sources).toHaveLength(3);
  });

  it("중간 폴더끼리 합쳐져도 출처를 남긴다", async () => {
    const result = await plan({
      [`${"여행".normalize("NFD")}\\제주\\a.jpg`]: jpeg("a"),
      "여행\\부산\\b.jpg": jpeg("b"),
    });
    expect(result.folders.find((f) => f.names.length === 1)?.sources).toHaveLength(2);
  });

  it("올릴 파일이 없는 폴더는 만들지 않는다", async () => {
    const result = await plan({
      "빈 폴더\\desktop.ini": new Uint8Array([1]),
      "같은 사진만\\x.jpg": jpeg("x"),
      "가\\x.jpg": jpeg("x"),
    });
    expect(result.folders.map((f) => f.names)).toEqual([["가"]]);
  });

  it("4단계로 깊어도 위에서부터 차례로 만든다", async () => {
    const result = await plan({ "가\\나\\다\\라\\a.jpg": jpeg("a"), "가\\b.jpg": jpeg("b") });
    expect(result.folders.map((f) => f.names.join("/"))).toEqual(["가", "가/나", "가/나/다", "가/나/다/라"]);
  });
});

describe("건너뛰는 것", () => {
  it("숨김·시스템 항목과 옆에 붙는 정보 파일은 사진 아님, 링크는 따라가지 않음으로 센다", async () => {
    const result = await plan({
      ".DS_Store": new Uint8Array([1]),
      "Thumbs.db": new Uint8Array([1]),
      "DESKTOP.INI": new Uint8Array([1]),
      "$RECYCLE.BIN\\a.jpg": jpeg("a"),
      "System Volume Information\\b.jpg": jpeg("b"),
      "@eaDir\\c.jpg": jpeg("c"),
      ".git\\d.jpg": jpeg("d"),
      "IMG_1.JPG.json": new Uint8Array([1]),
      "IMG_1.AAE": new Uint8Array([1]),
      "바로 가기": "link",
      "IMG_1.JPG": jpeg("1"),
    });
    const statuses = Object.fromEntries(result.outcomes.map((o) => [p.relative(ROOT, o.path), o.status]));
    expect(statuses).toEqual({
      ".DS_Store": "skipped",
      "$RECYCLE.BIN": "skipped",
      ".git": "skipped",
      "@eaDir": "skipped",
      "DESKTOP.INI": "skipped",
      "IMG_1.AAE": "skipped",
      "IMG_1.JPG": "upload",
      "IMG_1.JPG.json": "skipped",
      "System Volume Information": "skipped",
      "Thumbs.db": "skipped",
      "바로 가기": "unfollowed",
    });
    expect(find(result.outcomes, "$RECYCLE.BIN")).toMatchObject({ item: "folder" });
    expect(find(result.outcomes, "DESKTOP.INI")).toMatchObject({ item: "file" });
  });

  it("진짜 링크와 OneDrive 같은 클라우드 항목을 갈라 이유를 다르게 적고, 클라우드 항목은 열지 않는다", async () => {
    const source = fakeSource({ "링크": "link", "OneDrive 사진": "cloud", "IMG.JPG": "cloud" });
    const opened: string[] = [];
    const watched = { ...source, read: (file: string, onChunk: (c: Uint8Array) => void) => (opened.push(file), source.read(file, onChunk)) };
    const result = await makePlan(ROOT, { path: p, source: watched });
    expect(find(result.outcomes, "링크")).toMatchObject({ status: "unfollowed", target: LINK_TARGET, reason: expect.stringContaining("링크라") });
    expect(find(result.outcomes, "OneDrive 사진")).toMatchObject({ status: "unfollowed", target: null, reason: expect.stringContaining("OneDrive") });
    expect(find(result.outcomes, "IMG.JPG")).toMatchObject({ status: "unfollowed", target: null });
    expect(opened).toEqual([]);
  });
});

describe("못 올리는 파일", () => {
  it("빈 파일, 5GB가 넘는 파일, WebM, 모르는 형식은 이유와 함께 남긴다", async () => {
    const result = await plan({
      "빈.jpg": new Uint8Array(0),
      "큰 영상.MOV": { size: MAX_FILE_BYTES + 1 },
      "딱 맞는 영상.MOV": { size: MAX_FILE_BYTES, bytes: new Uint8Array([0, 0, 0, 0x14, ...new TextEncoder().encode("ftypqt  ")]) },
      "화면.webm": webm(),
      "메모.txt": new TextEncoder().encode("안녕"),
    });
    expect(find(result.outcomes, "빈.jpg")).toMatchObject({ status: "rejected", reason: "빈 파일이에요" });
    expect(find(result.outcomes, "큰 영상.MOV")).toMatchObject({ status: "rejected", reason: "5GB가 넘어 올릴 수 없어요" });
    // 크기는 맞지만 읽은 바이트가 적다. 실제 디스크라면 읽는 동안 파일이 바뀐 경우다.
    expect(find(result.outcomes, "딱 맞는 영상.MOV")).toMatchObject({ status: "rejected", reason: "읽는 동안 파일이 바뀌었어요" });
    expect(find(result.outcomes, "화면.webm")).toMatchObject({ status: "rejected", reason: "WEBM는 앱에서 열 수 없어요" });
    expect(find(result.outcomes, "메모.txt")).toMatchObject({ status: "rejected", reason: "사진이나 영상으로 읽을 수 없는 파일이에요" });
  });

  it("크기는 같은 채로 읽는 동안 고친 시각이 바뀌면 못 올린다", async () => {
    const result = await plan({ "편집 중.jpg": { bytes: jpeg("edit"), touchedWhileRead: true } });
    expect(find(result.outcomes, "편집 중.jpg")).toMatchObject({ status: "rejected", reason: "읽는 동안 파일이 바뀌었어요" });
  });

  it("해시는 조각을 이어 내용 전체로 만든다", async () => {
    const bytes = jpeg("hello");
    const result = await plan({ "a.jpg": bytes });
    expect(find(result.outcomes, "a.jpg")).toMatchObject({
      sha256: createHash("sha256").update(bytes).digest("hex"),
      md5: createHash("md5").update(bytes).digest("hex"),
      size: bytes.length,
    });
  });
});

describe("같은 사진", () => {
  it("세 곳에 있으면 경로 글자 순으로 첫 곳에만 올리고 나머지는 어디로 갔는지 남긴다", async () => {
    const result = await plan({
      "여행\\x.jpg": jpeg("same"),
      "간직\\x.jpg": jpeg("same"),
      "간직\\2024\\x.jpg": jpeg("same"),
    });
    const kept = p.join(ROOT, "간직\\x.jpg");
    expect(find(result.outcomes, "간직\\x.jpg")).toMatchObject({ status: "upload", folder: ["간직"] });
    expect(find(result.outcomes, "간직\\2024\\x.jpg")).toMatchObject({ status: "duplicate", keptPath: kept });
    expect(find(result.outcomes, "여행\\x.jpg")).toMatchObject({ status: "duplicate", keptPath: kept });
    expect(result.folders.map((f) => f.names.join("/"))).toEqual(["간직"]);
  });

  it("목록이 어떤 순서로 와도 같은 곳을 고른다", async () => {
    const tree = { "b\\x.jpg": jpeg("s"), "a\\x.jpg": jpeg("s") };
    const reversed = { "a\\x.jpg": jpeg("s"), "b\\x.jpg": jpeg("s") };
    const upload = async (t: typeof tree) => (await plan(t)).outcomes.find((o) => o.status === "upload")?.path;
    expect(await upload(tree)).toBe(await upload(reversed));
  });
});

describe("윈도우 경로", () => {
  it("드라이브 글자와 260자가 넘는 깊은 경로도 그대로 다룬다", async () => {
    const deep = Array.from({ length: 8 }, (_, i) => `${i}${"폴".repeat(40)}`).join("\\");
    const result = await plan({ [`${deep}\\IMG.JPG`]: jpeg("deep") });
    const outcome = result.outcomes[0]!;
    expect(outcome.path.length).toBeGreaterThan(260);
    expect(outcome.path.startsWith("D:\\사진\\")).toBe(true);
    expect(outcome).toMatchObject({ status: "upload" });
    expect(result.folders).toHaveLength(8);
  });

  it("드라이브 맨 위(D:\\)를 골라도 된다", async () => {
    const result = await plan({ "a.jpg": jpeg("a"), "폴더\\b.jpg": jpeg("b") }, "D:\\");
    expect(result.outcomes.map((o) => o.path)).toEqual(["D:\\a.jpg", "D:\\폴더\\b.jpg"]);
  });
});
