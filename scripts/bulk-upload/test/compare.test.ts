/**
 * 계획과 서버 목록 견주기(`src/compare.ts`). 서버에 닿지 않고 만든 계획과 목록으로 본다.
 */
import { describe, expect, it } from "vitest";
import {
  compare,
  comparisonRows,
  folderRows,
  monthlyCost,
  readSnapshot,
  SNAPSHOT_ATTEMPTS,
  type ServerFolder,
  type ServerPhoto,
  type Snapshot,
  summarizeComparison,
} from "../src/compare.ts";
import { openClient, parseServer, type Server, ServerError } from "../src/server.ts";
import { pathOf, startFakeServer } from "./fakeServer.ts";
import type { Meta } from "../src/metadata.ts";
import type { AppPath, Outcome, Plan } from "../src/plan.ts";

const sha = (tag: string) => tag.padEnd(64, "0");
const GB = 1024 ** 3;

function upload(path: string, folder: AppPath, tag: string, extra: { size?: number; live?: string; liveBytes?: number; bundle?: { id: string; partner: string; role: "raw" | "picture" } } = {}): Outcome {
  const segments = path.split("\\");
  const meta = {
    fields: {
      file_name: segments.at(-1)!,
      sha256: sha(tag),
      kind: extra.live === undefined ? "photo" : "live",
      ...(extra.live === undefined ? {} : { live_video: { sha256: sha(extra.live), bytes: extra.liveBytes ?? 50, md5: "0".repeat(32) } }),
      ...(extra.bundle === undefined ? {} : { bundle_id: extra.bundle.id, source_asset_id: `pc:${extra.bundle.id}` }),
    },
    ...(extra.bundle === undefined ? {} : { bundle: { id: extra.bundle.id, partnerPath: extra.bundle.partner, role: extra.bundle.role } }),
  } as unknown as Meta;
  return {
    status: "upload",
    path,
    segments,
    folder,
    size: extra.size ?? 100,
    mtimeMs: 0,
    format: { kind: "photo", format: "jpeg", mime: "image/jpeg", extension: "jpg" } as never,
    sha256: sha(tag),
    md5: "0".repeat(32),
    meta,
  };
}

function planOf(outcomes: Outcome[]): Plan {
  return { root: "D:\\사진", inboxSources: ["D:\\사진"], outcomes, folders: [], metadata: {} as never };
}

const FOLDERS: ServerFolder[] = [
  { id: "folder-inbox", parent_id: null, name: "받은 편지함" },
  { id: "folder-travel", parent_id: null, name: "여행" },
  { id: "folder-jeju", parent_id: "folder-travel", name: "2026.10 제주" },
];

function photo(tag: string, folder_id: string, extra: Partial<ServerPhoto> = {}): ServerPhoto {
  return { id: `photo-${tag}`, sha256: sha(tag), folder_id, bytes: 100, live_video_key: null, bundle_id: null, deleted_at: null, ...extra };
}

function snapshotOf(photos: ServerPhoto[] = [], trash: ServerPhoto[] = []): Snapshot {
  return { inboxId: "folder-inbox", folders: FOLDERS, photos, trash };
}

describe("사진마다 나누기", () => {
  it("서버에 없으면 새로 올림, 있으면 이미 있음, 휴지통에 있으면 휴지통에 있음", () => {
    const plan = planOf([upload("D:\\사진\\a.jpg", [], "a"), upload("D:\\사진\\b.jpg", [], "b"), upload("D:\\사진\\c.jpg", [], "c")]);
    const result = compare(plan, snapshotOf([photo("b", "folder-inbox")], [photo("c", "folder-inbox", { deleted_at: "2026-12-20T00:00:00Z", purging: true })]));

    expect(result.matched.map((m) => [m.outcome.path, m.verdict, m.serverPhoto?.id ?? null, m.notes])).toEqual([
      ["D:\\사진\\a.jpg", "new", null, []],
      ["D:\\사진\\b.jpg", "exists", "photo-b", []],
      ["D:\\사진\\c.jpg", "trash", "photo-c", ["purging"]],
    ]);
    expect(result.counts).toMatchObject({ new: 1, exists: 1, trash: 1 });
  });

  it("합계는 훑은 항목 수와 같다. 올리지 않는 항목도 그대로 센다", () => {
    const others: Outcome[] = [
      { ...(upload("D:\\사진\\x\\a.jpg", ["x"], "a") as Extract<Outcome, { status: "upload" }>), status: "duplicate", keptPath: "D:\\사진\\a.jpg" } as Outcome,
      { status: "rejected", path: "D:\\사진\\v.webm", segments: ["v.webm"], item: "file", reason: "WEBM는 앱에서 열 수 없어요" },
      { status: "skipped", path: "D:\\사진\\a.json", segments: ["a.json"], item: "file", reason: "정보 파일(.json)" },
      { status: "unfollowed", path: "D:\\사진\\링크", segments: ["링크"], item: "file", target: null, reason: "클라우드" },
      { ...(upload("D:\\사진\\l.mov", [], "v") as Extract<Outcome, { status: "upload" }>), status: "live_video", photoPath: "D:\\사진\\l.heic" } as Outcome,
    ];
    const plan = planOf([upload("D:\\사진\\a.jpg", [], "a"), upload("D:\\사진\\l.heic", [], "l", { live: "v" }), ...others]);
    const result = compare(plan, snapshotOf([photo("a", "folder-inbox")]));

    expect(result.counts).toEqual({ new: 1, exists: 1, trash: 0, live_video: 1, duplicate: 1, rejected: 1, skipped: 1, unfollowed: 1 });
    expect(Object.values(result.counts).reduce((a, b) => a + b)).toBe(plan.outcomes.length);
    expect(summarizeComparison(result, "서버: 로컬")).toContain("합계: 훑은 항목 7개 = 새로 올림 1 + 라이브 영상 1 + 이미 있음 1");
  });

  it("사진 정보를 읽지 않은 계획은 견주지 않는다", () => {
    const bare = { ...upload("D:\\사진\\a.jpg", [], "a"), meta: undefined } as Outcome;
    expect(() => compare(planOf([bare]), snapshotOf())).toThrow("사진 정보");
  });
});

describe("짝의 반쪽만 서버에 있을 때", () => {
  it("라이브 포토가 서버에 영상 없이 있으면 이미 있음으로 두고 영상은 올리지 않는다고 적는다", () => {
    const plan = planOf([upload("D:\\사진\\l.heic", [], "l", { live: "v" }), upload("D:\\사진\\m.heic", [], "m", { live: "w" })]);
    const result = compare(plan, snapshotOf([photo("l", "folder-inbox"), photo("m", "folder-inbox", { live_video_key: `live/${sha("w")}.mov` })]));

    expect(result.matched.map((m) => [m.verdict, m.notes])).toEqual([
      ["exists", ["live_without_video"]],
      ["exists", []],
    ]);
    expect(result.newBytes).toBe(0);
    expect(summarizeComparison(result, "")).toContain("라이브 포토인데 서버에는 영상 없이 있음 (영상은 올리지 않아요) 1장");
  });

  it("라이브 영상이 서버에 따로 영상으로 있으면 새로 올리되 알린다. 크기는 영상까지 센다", () => {
    const plan = planOf([upload("D:\\사진\\l.heic", [], "l", { live: "v", size: 300, liveBytes: 700 })]);
    const result = compare(plan, snapshotOf([photo("v", "folder-inbox")]));

    expect(result.matched.map((m) => [m.verdict, m.notes])).toEqual([["new", ["live_video_standalone"]]]);
    expect(result.newBytes).toBe(1000);
  });

  it("RAW 묶음의 한쪽이 묶음 없이 서버에 있으면, 그쪽은 이미 있음이고 새로 올리는 짝에 묶이지 않는다고 적는다", () => {
    const bundle = "pc-1";
    const plan = planOf([
      upload("D:\\사진\\IMG_1.JPG", [], "j", { bundle: { id: bundle, partner: "D:\\사진\\IMG_1.CR3", role: "picture" } }),
      upload("D:\\사진\\IMG_1.CR3", [], "r", { bundle: { id: bundle, partner: "D:\\사진\\IMG_1.JPG", role: "raw" } }),
    ]);
    const result = compare(plan, snapshotOf([photo("j", "folder-inbox")]));

    expect(result.matched.map((m) => [m.outcome.path, m.verdict, m.notes])).toEqual([
      ["D:\\사진\\IMG_1.JPG", "exists", ["bundle_outside"]],
      ["D:\\사진\\IMG_1.CR3", "new", ["bundle_partner_outside"]],
    ]);
  });

  it("RAW 묶음의 한쪽이 같은 묶음 번호로 이미 있으면(이어 하기) 알리지 않는다", () => {
    const bundle = "pc-1";
    const plan = planOf([
      upload("D:\\사진\\IMG_1.JPG", [], "j", { bundle: { id: bundle, partner: "D:\\사진\\IMG_1.CR3", role: "picture" } }),
      upload("D:\\사진\\IMG_1.CR3", [], "r", { bundle: { id: bundle, partner: "D:\\사진\\IMG_1.JPG", role: "raw" } }),
    ]);
    const result = compare(plan, snapshotOf([photo("j", "folder-inbox", { bundle_id: bundle })]));

    expect(result.matched.map((m) => [m.verdict, m.notes])).toEqual([
      ["exists", []],
      ["new", []],
    ]);
  });

  it("RAW 묶음의 한쪽이 휴지통에 있으면 새로 올리는 짝에 적는다", () => {
    const bundle = "pc-1";
    const plan = planOf([
      upload("D:\\사진\\IMG_1.JPG", [], "j", { bundle: { id: bundle, partner: "D:\\사진\\IMG_1.CR3", role: "picture" } }),
      upload("D:\\사진\\IMG_1.CR3", [], "r", { bundle: { id: bundle, partner: "D:\\사진\\IMG_1.JPG", role: "raw" } }),
    ]);
    const result = compare(plan, snapshotOf([], [photo("j", "folder-inbox", { bundle_id: bundle, deleted_at: "2026-12-20T00:00:00Z" })]));

    expect(result.matched.map((m) => [m.verdict, m.notes])).toEqual([
      ["trash", []],
      ["new", ["bundle_partner_trash"]],
    ]);
  });
});

describe("폴더", () => {
  it("새로 올릴 사진이 있는 폴더만 고르고, 서버에 같은 경로가 있으면 그 폴더를 쓴다", () => {
    const plan = planOf([
      upload("D:\\사진\\여행\\2026.10 제주\\1일차\\a.jpg", ["여행", "2026.10 제주", "1일차"], "a"),
      upload("D:\\사진\\여행\\2026.10 제주\\b.jpg", ["여행", "2026.10 제주"], "b"),
      upload("D:\\사진\\간직\\c.jpg", ["간직"], "c"),
      upload("D:\\사진\\d.jpg", [], "d"),
    ]);
    // c는 이미 있어 간직 폴더는 만들 필요가 없다.
    const result = compare(plan, snapshotOf([photo("c", "folder-inbox")]));

    expect(result.folders.map((f) => [f.names.join("/"), f.id, f.files])).toEqual([
      ["여행", "folder-travel", 0],
      ["여행/2026.10 제주", "folder-jeju", 1],
      ["여행/2026.10 제주/1일차", null, 1],
    ]);
    expect(result.elsewhere).toBe(1);
    expect(folderRows(result).slice(1)).toEqual([
      ["여행", "이미 있음", 0, "folder-travel", ""],
      ["여행 / 2026.10 제주", "이미 있음", 1, "folder-jeju", ""],
      ["여행 / 2026.10 제주 / 1일차", "새로 만듦", 1, "", ""],
    ]);
    const summary = summarizeComparison(result, "");
    expect(summary).toContain("새로 만들 폴더    1개   이미 있는 폴더 2개에도 넣음");
    expect(summary).toContain("+ 여행 / 2026.10 제주 / 1일차 (1장)");
    expect(summary).toContain("계획과 다른 폴더에 있음 1장");
  });

  it("이름은 글자 그대로 견준다. 대소문자가 다르면 다른 폴더다(서버의 유니크 인덱스와 같다)", () => {
    const plan = planOf([upload("D:\\사진\\Travel\\a.jpg", ["Travel"], "a")]);
    const snapshot = { ...snapshotOf(), folders: [...FOLDERS, { id: "folder-t", parent_id: null, name: "travel" }] };
    const result = compare(plan, snapshot);
    expect(result.folders.map((f) => [f.id, f.caseVariant])).toEqual([[null, "travel"]]);
    // 저절로 합치지 않고 알리기만 한다.
    expect(summarizeComparison(result, "")).toContain("!! 서버에 대소문자만 다른 폴더가 있어 따로 만들어요 1개");
    expect(summarizeComparison(result, "")).toContain("Travel ↔ 서버 travel");
    expect(folderRows(result)[1]![4]).toBe('서버에 대소문자만 다른 "travel"가 있음');
  });

  it("대소문자만 다른 폴더는 같은 위치에서만 찾는다", () => {
    const plan = planOf([upload("D:\\사진\\여행\\Jeju\\a.jpg", ["여행", "Jeju"], "a")]);
    const snapshot = { ...snapshotOf(), folders: [...FOLDERS, { id: "folder-j", parent_id: null, name: "jeju" }] };
    expect(compare(plan, snapshot).folders.map((f) => [f.names.join("/"), f.caseVariant])).toEqual([
      ["여행", undefined],
      ["여행/Jeju", undefined],
    ]);
  });

  it("이미 있는 사진이 계획과 같은 폴더에 있으면 다른 폴더로 세지 않는다", () => {
    const plan = planOf([upload("D:\\사진\\여행\\2026.10 제주\\a.jpg", ["여행", "2026.10 제주"], "a"), upload("D:\\사진\\b.jpg", [], "b")]);
    const result = compare(plan, snapshotOf([photo("a", "folder-jeju"), photo("b", "folder-inbox")]));
    expect(result.elsewhere).toBe(0);
    expect(result.folders).toEqual([]);
  });
});

describe("보고", () => {
  it("올릴 장 수와 크기, 비용, 마지막 줄을 적는다", () => {
    const plan = planOf([upload("D:\\사진\\a.jpg", [], "a", { size: 2 * GB }), upload("D:\\사진\\b.jpg", [], "b")]);
    const result = compare(plan, snapshotOf([photo("b", "folder-inbox", { bytes: 9 * GB })]));
    const summary = summarizeComparison(result, "서버: STAGING  https://example.test/api");

    expect(summary.split("\n")[0]).toBe("서버: STAGING  https://example.test/api");
    expect(summary).toContain("올릴 것          1장  2.0GB   (사진 1)");
    expect(summary).toContain("이미 서버에 있음  1장");
    expect(summary).toContain("서버 지금 9.0GB + 올릴 것 2.0GB = 11.0GB");
    expect(summary).toContain("무료 10GB를 넘는 1.0GB에 한 달 약 $0.01 (2027-01-01 뒤 새 구독이면 $0.02)");
    expect(summary.trimEnd().endsWith("아직 아무것도 올리지 않았어요.")).toBe(true);
  });

  it("비용은 무료 10GB를 넘는 만큼만 센다", () => {
    expect(monthlyCost(5 * GB)).toMatchObject({ billableGb: 0, now: 0 });
    expect(monthlyCost(110 * GB)).toMatchObject({ billableGb: 100, now: 1.5 });
    expect(monthlyCost(110 * GB).newSubscription).toBeCloseTo(1.85);
  });

  it("파일 CSV는 사진마다 한 줄이고 새로 올릴 것의 크기는 라이브 영상까지 센다", () => {
    const plan = planOf([upload("D:\\사진\\l.heic", [], "l", { live: "v", size: 300, liveBytes: 700 }), upload("D:\\사진\\b.jpg", [], "b")]);
    const rows = comparisonRows(compare(plan, snapshotOf([photo("b", "folder-inbox")])));
    expect(rows.slice(1).map((row) => [row[0], row[1], row[3], row[5]])).toEqual([
      ["새로 올림", "D:\\사진\\l.heic", 1000, ""],
      ["이미 있음", "D:\\사진\\b.jpg", 100, "photo-b"],
    ]);
  });
});

describe("서버 목록 받기", () => {
  const COOKIE = "c25hcHNob3Q.c2lnbmF0dXJl";

  /** `revisions(n)`이 n번째 받기에서 [폴더, 사진, 휴지통]의 revision을 준다. */
  async function serveLists(revisions: (round: number) => [string, string, string]) {
    let round = 0;
    const server = await startFakeServer((request) => {
      const path = pathOf(request.url);
      if (path === "/folders/inbox") {
        round++;
        return { body: { id: "folder-inbox" } };
      }
      const [folders, photos, trash] = revisions(round);
      if (path === "/folders") return { body: { items: FOLDERS, next_cursor: null, revision: folders } };
      if (path === "/photos") return { body: { items: [photo("a", "folder-inbox")], next_cursor: null, revision: photos } };
      return { body: { items: [], next_cursor: null, revision: trash } };
    });
    return { server, client: openClient(parseServer(server.url) as Server, COOKIE) };
  }

  it("세 목록의 시점이 다르면 처음부터 다시 받는다(사진 목록과 휴지통 사이에 복구된 사진을 놓치지 않게)", async () => {
    const { server, client } = await serveLists((round) => (round === 1 ? ["1.0.0.0.0", "1.0.0.0.0", "2.0.0.0.0"] : ["2.0.0.0.0", "2.0.0.0.0", "2.0.0.0.0"]));
    try {
      const snapshot = await readSnapshot(client);
      expect(snapshot.photos.map((p) => p.id)).toEqual(["photo-a"]);
      expect(server.requests.filter((r) => pathOf(r.url) === "/photos/trash")).toHaveLength(2);
    } finally {
      await server.close();
    }
  });

  it("계속 다르면 정한 횟수만큼만 받고 멈춘다", async () => {
    const { server, client } = await serveLists((round) => ["1", "1", String(round + 1)]);
    try {
      await expect(readSnapshot(client)).rejects.toThrow(ServerError);
      expect(server.requests.filter((r) => pathOf(r.url) === "/folders/inbox")).toHaveLength(SNAPSHOT_ATTEMPTS);
    } finally {
      await server.close();
    }
  });
});
