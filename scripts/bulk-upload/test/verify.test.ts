/**
 * `verify`가 파일마다 하나의 결과를 정하고, 확인하지 못한 것을 "서버에 있음"으로 세지 않는지 본다.
 * 서버 목록은 손으로 만든다. 서버와 실제로 견주는 것은 `verifyLocal.test.ts`가 본다.
 */
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { compare, type ServerPhoto, type Snapshot } from "../src/compare.ts";
import type { Outcome, PlannedFile } from "../src/plan.ts";
import { type Check, missingRows, notOnServer, ON_SERVER, verify, verifyRows, verifySummary } from "../src/verify.ts";
import { CR3, JPEG, jpegBytes, MOV, plannedFile, planOf } from "./fakePlan.ts";

const TRIP = ["여행", "2024.10 제주"];

describe("verify", () => {
  let root: string;
  beforeAll(async () => {
    root = await mkdtemp(path.join(tmpdir(), "bulk-verify-"));
  });
  afterAll(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const file = async (relative: string, folder: readonly string[], format = JPEG) =>
    plannedFile(root, relative, format === JPEG ? await jpegBytes(relative) : Buffer.from(`가짜 ${relative}`), format, folder);

  let serial = 0;
  const photo = (f: PlannedFile, extra: Partial<ServerPhoto> = {}): ServerPhoto => ({
    id: `photo-${++serial}`,
    sha256: f.sha256,
    folder_id: "folder-jeju",
    bytes: f.size,
    live_video_key: null,
    bundle_id: null,
    deleted_at: null,
    ...extra,
  });

  it("파일마다 하나로 나누고, 모두 N이 나눈 합과 같다", async () => {
    const planned = await file("여행/2024.10 제주/planned.jpg", TRIP);
    const moved = await file("여행/2024.10 제주/moved.jpg", TRIP);
    const inbox = await file("inbox.jpg", []);
    const fresh = await file("여행/2024.10 제주/new.jpg", TRIP);
    const trashed = await file("trash.jpg", []);
    const otherSize = await file("size.jpg", []);
    const liveOk = { photo: await file("live-ok.jpg", []), video: await file("live-ok.mov", [], MOV) };
    const liveOff = { photo: await file("live-off.jpg", []), video: await file("live-off.mov", [], MOV) };
    const liveNew = { photo: await file("live-new.jpg", []), video: await file("live-new.mov", [], MOV) };
    const liveLoose = { photo: await file("live-loose.jpg", []), video: await file("live-loose.mov", [], MOV) };
    const liveTrash = { photo: await file("live-trash.jpg", []), video: await file("live-trash.mov", [], MOV) };
    const raw = { picture: await file("카메라/IMG_1.JPG", ["카메라"]), raw: await file("카메라/IMG_1.CR3", ["카메라"], CR3) };

    const plan = planOf(root, [
      { kind: "photo", file: planned },
      { kind: "photo", file: moved },
      { kind: "photo", file: inbox },
      { kind: "photo", file: fresh },
      { kind: "photo", file: trashed },
      { kind: "photo", file: otherSize },
      { kind: "live", ...liveOk },
      { kind: "live", ...liveOff },
      { kind: "live", ...liveNew },
      { kind: "live", ...liveLoose },
      { kind: "live", ...liveTrash },
      { kind: "raw", ...raw },
    ]);
    const duplicateOf = (kept: PlannedFile, relative: string): Outcome => ({
      status: "duplicate",
      ...kept,
      path: path.join(root, relative),
      segments: relative.split("/"),
      keptPath: kept.path,
    });
    const passed = (status: "rejected" | "skipped" | "unfollowed", relative: string, reason: string, item: "file" | "folder" = "file"): Outcome =>
      ({ status, path: path.join(root, relative), segments: relative.split("/"), item, reason, ...(status === "unfollowed" ? { target: null } : {}) }) as Outcome;
    plan.outcomes.push(
      duplicateOf(planned, "복사본/planned.jpg"),
      duplicateOf(fresh, "복사본/new.jpg"),
      duplicateOf(trashed, "복사본/trash.jpg"),
      passed("rejected", "clip.webm", "WEBM는 앱에서 열 수 없어요"),
      passed("unfollowed", "OneDrive", "클라우드 파일이라 열지 않았어요", "folder"),
      passed("skipped", "IMG_1.AAE", "아이폰 편집 정보(.AAE)"),
    );

    const snapshot: Snapshot = {
      inboxId: "folder-inbox",
      folders: [
        { id: "folder-inbox", parent_id: null, name: "받은 편지함" },
        { id: "folder-trip", parent_id: null, name: "여행" },
        { id: "folder-jeju", parent_id: "folder-trip", name: "2024.10 제주" },
        { id: "folder-camera", parent_id: null, name: "카메라" },
      ],
      photos: [
        photo(planned),
        photo(moved, { folder_id: "folder-inbox" }),
        photo(inbox, { folder_id: "folder-inbox" }),
        // 같은 해시인데 크기가 다르면 같은 파일이라고 믿지 않는다.
        photo(otherSize, { folder_id: "folder-inbox", bytes: otherSize.size + 1 }),
        photo(liveOk.photo, { folder_id: "folder-inbox", live_video_key: `live/${liveOk.video.sha256}.mov` }),
        // 앱에서 라이브를 끈 사진은 목록에 영상 키가 없다(30일 뒤 영상이 지워진다).
        photo(liveOff.photo, { folder_id: "folder-inbox", live_video_key: null }),
        // 사진은 없고 영상만 따로 한 장으로 있다.
        photo(liveLoose.video, { folder_id: "folder-inbox" }),
        photo(raw.picture, { folder_id: "folder-camera", bundle_id: null }),
        photo(raw.raw, { folder_id: "folder-camera", bundle_id: null }),
      ],
      trash: [photo(trashed, { deleted_at: "2026-12-20T00:00:00Z" }), photo(liveTrash.photo, { deleted_at: "2026-12-20T00:00:00Z" })],
    };

    const result = verify(compare(plan, snapshot));
    const byName = Object.fromEntries(result.rows.map((row) => [path.relative(root, row.path), row.check]));
    expect(byName).toEqual<Record<string, Check>>({
      "여행/2024.10 제주/planned.jpg": "planned",
      "여행/2024.10 제주/moved.jpg": "moved",
      "inbox.jpg": "planned",
      "여행/2024.10 제주/new.jpg": "missing",
      "trash.jpg": "trash",
      "size.jpg": "missing",
      "live-ok.jpg": "planned",
      "live-ok.mov": "live",
      "live-off.jpg": "planned",
      "live-off.mov": "missing",
      "live-new.jpg": "missing",
      "live-new.mov": "missing",
      "live-loose.jpg": "missing",
      "live-loose.mov": "copy",
      "live-trash.jpg": "trash",
      "live-trash.mov": "trash",
      "카메라/IMG_1.JPG": "unbundled",
      "카메라/IMG_1.CR3": "unbundled",
      "복사본/planned.jpg": "copy",
      "복사본/new.jpg": "missing",
      "복사본/trash.jpg": "trash",
      "clip.webm": "rejected",
      OneDrive: "rejected",
      "IMG_1.AAE": "not_photo",
    });
    expect(result.counts).toEqual({ planned: 4, moved: 1, copy: 2, live: 1, unbundled: 2, trash: 4, missing: 7, rejected: 2, not_photo: 1 });
    expect(notOnServer(result)).toBe(13);

    const summary = verifySummary(result, "서버: 로컬  http://127.0.0.1", 1);
    expect(summary).toContain(
      "모두 24 = 계획한 폴더 4 + 다른 폴더 1 + 같은 사진 2 + 라이브 영상 1 + 묶음 다름 2 + 휴지통 4 + 서버에 없음 7 + 올릴 수 없음 2 + 사진 아님 1",
    );
    expect(summary).toContain("서버에 없는 사진 13개가 있어요");
    expect(summary).toContain("원본을 지워도 된다는 뜻이 아니에요");
    expect(summary).toContain("따라가지 않은 링크·클라우드 파일 1개");

    // "서버에 있음" 목록은 서버에 있다고 확인한 것만, "서버에 없음" 목록은 그 나머지 전부다.
    expect(verifyRows(result)).toHaveLength(25);
    const missing = missingRows(result).slice(1);
    expect(missing).toHaveLength(14);
    expect(missing.every(([label]) => ["휴지통에 있음", "서버에 없음", "올릴 수 없던 파일", "사진 아님"].includes(String(label)))).toBe(true);
  });

  it("서버에 있음으로 센 파일은 모두 휴지통 밖에 같은 해시와 크기로 있거나, 그 해시의 영상 키가 붙은 사진이 있다", async () => {
    const a = await file("정리/a.jpg", ["정리"]);
    const b = { photo: await file("정리/b.jpg", ["정리"]), video: await file("정리/b.mov", ["정리"], MOV) };
    const c = await file("정리/c.jpg", ["정리"]);
    const plan = planOf(root, [{ kind: "photo", file: a }, { kind: "live", ...b }, { kind: "photo", file: c }]);
    const snapshot: Snapshot = {
      inboxId: "folder-inbox",
      folders: [{ id: "folder-inbox", parent_id: null, name: "받은 편지함" }],
      // b의 사진에 다른 영상의 키가 붙어 있다. c는 휴지통 목록에만 있다.
      photos: [photo(a, { folder_id: "folder-inbox" }), photo(b.photo, { folder_id: "folder-inbox", live_video_key: `live/${c.sha256}.mov` })],
      trash: [photo(c, { deleted_at: "2026-12-20T00:00:00Z" })],
    };
    const result = verify(compare(plan, snapshot));
    const active = new Map(snapshot.photos.map((p) => [p.sha256, p]));
    const outcomes = new Map(plan.outcomes.map((o) => [o.path, o]));
    for (const row of result.rows.filter((r) => ON_SERVER.has(r.check))) {
      const o = outcomes.get(row.path)! as Extract<Outcome, { sha256: string }>;
      const direct = active.get(o.sha256);
      const carrier = snapshot.photos.find((p) => p.live_video_key === `live/${o.sha256}.mov`);
      expect(direct?.bytes === o.size || carrier !== undefined).toBe(true);
    }
    expect(result.rows.map((r) => r.check)).toEqual(["moved", "moved", "missing", "trash"]);
  });
});
