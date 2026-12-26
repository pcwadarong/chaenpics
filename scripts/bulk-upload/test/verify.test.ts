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
    const byName = Object.fromEntries(result.rows.map((row) => [path.relative(root, row.path).split(path.sep).join("/"), row.check]));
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
    expect(result.counts).toEqual({ planned: 4, moved: 1, copy: 2, live: 1, unbundled: 2, trash: 4, missing: 7, rejected: 2, unseen: 0, not_photo: 1, system: 0 });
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

  it("같은 라이브 포토가 두 폴더에 있으면 둘째 영상도 사진에 붙은 영상 키로 서버에 있음으로 센다", async () => {
    const photoBytes = await jpegBytes("두 폴더 라이브");
    const videoBytes = Buffer.from("두 폴더 라이브 영상");
    const a = { photo: await plannedFile(root, "A/IMG_1.jpg", photoBytes, JPEG, ["A"]), video: await plannedFile(root, "A/IMG_1.MOV", videoBytes, MOV, ["A"]) };
    const b = { photo: await plannedFile(root, "B/IMG_1.jpg", photoBytes, JPEG, ["B"]), video: await plannedFile(root, "B/IMG_1.MOV", videoBytes, MOV, ["B"]) };
    const c = { photo: await plannedFile(root, "C/IMG_2.jpg", await jpegBytes("휴지통 라이브"), JPEG, ["C"]), video: await plannedFile(root, "C/IMG_2.MOV", Buffer.from("휴지통 라이브 영상"), MOV, ["C"]) };
    const plan = planOf(root, [{ kind: "live", ...a }, { kind: "live", ...c }]);
    const copyOf = (kept: PlannedFile, file: PlannedFile): Outcome => ({ status: "duplicate", ...file, keptPath: kept.path });
    plan.outcomes.push(copyOf(a.photo, b.photo), copyOf(a.video, b.video), copyOf(c.video, { ...c.video, path: path.join(root, "D/IMG_2.MOV"), segments: ["D", "IMG_2.MOV"] }));
    const snapshot: Snapshot = {
      inboxId: "folder-inbox",
      folders: [{ id: "folder-a", parent_id: null, name: "A" }, { id: "folder-c", parent_id: null, name: "C" }],
      photos: [photo(a.photo, { folder_id: "folder-a", live_video_key: `live/${a.video.sha256}.mov` })],
      trash: [photo(c.photo, { folder_id: "folder-c", live_video_key: `live/${c.video.sha256}.mov`, deleted_at: "2026-12-20T00:00:00Z" })],
    };
    const result = verify(compare(plan, snapshot));
    expect(Object.fromEntries(result.rows.map((row) => [path.relative(root, row.path).split(path.sep).join("/"), row.check]))).toEqual({
      "A/IMG_1.jpg": "planned",
      "A/IMG_1.MOV": "live",
      "C/IMG_2.jpg": "trash",
      "C/IMG_2.MOV": "trash",
      "B/IMG_1.jpg": "copy",
      "B/IMG_1.MOV": "copy",
      "D/IMG_2.MOV": "trash",
    });
  });

  it("짝 사진 없이 따로 있는 MOV도 다른 사진의 라이브 영상으로 서버에 있으면 있음으로 센다", async () => {
    const alone = await plannedFile(root, "따로/IMG_9.MOV", Buffer.from("따로 있는 라이브 영상"), MOV, ["따로"]);
    const aloneTrash = await plannedFile(root, "따로/IMG_8.MOV", Buffer.from("휴지통 사진의 영상"), MOV, ["따로"]);
    const plan = planOf(root, [{ kind: "photo", file: alone }, { kind: "photo", file: aloneTrash }]);
    plan.outcomes.push({ status: "duplicate", ...alone, path: path.join(root, "또/IMG_9.MOV"), segments: ["또", "IMG_9.MOV"], keptPath: alone.path });
    const carrierPhoto = await plannedFile(root, "폰/IMG_9.HEIC", await jpegBytes("폰에서 올린 사진"), JPEG, ["폰"]);
    const trashedPhoto = await plannedFile(root, "폰/IMG_8.HEIC", await jpegBytes("폰에서 지운 사진"), JPEG, ["폰"]);
    const snapshot: Snapshot = {
      inboxId: "folder-inbox",
      folders: [{ id: "folder-inbox", parent_id: null, name: "받은 편지함" }],
      photos: [photo(carrierPhoto, { folder_id: "folder-inbox", live_video_key: `live/${alone.sha256}.mov` })],
      trash: [photo(trashedPhoto, { folder_id: "folder-inbox", live_video_key: `live/${aloneTrash.sha256}.mov`, deleted_at: "2026-12-20T00:00:00Z" })],
    };
    const result = verify(compare(plan, snapshot));
    expect(Object.fromEntries(result.rows.map((row) => [path.relative(root, row.path).split(path.sep).join("/"), row.check]))).toEqual({
      "따로/IMG_9.MOV": "live",
      "따로/IMG_8.MOV": "trash",
      "또/IMG_9.MOV": "copy",
    });
    expect(notOnServer(result)).toBe(1);
  });

  it("사진의 크기가 서버와 다르면 그 사진에 붙은 영상도 라이브 영상으로 세지 않는다", async () => {
    const live = { photo: await file("크기/live.jpg", []), video: await file("크기/live.mov", [], MOV) };
    const plan = planOf(root, [{ kind: "live", ...live }]);
    const snapshot: Snapshot = {
      inboxId: "folder-inbox",
      folders: [{ id: "folder-inbox", parent_id: null, name: "받은 편지함" }],
      photos: [photo(live.photo, { folder_id: "folder-inbox", bytes: live.photo.size + 1, live_video_key: `live/${live.video.sha256}.mov` })],
      trash: [],
    };
    expect(verify(compare(plan, snapshot)).rows.map((row) => row.check)).toEqual(["missing", "missing"]);
  });

  it("안을 보지 않은 숨김 폴더와 파일이 아닌 항목은 서버에 없음 쪽에 세고, 이름이 정해진 시스템 폴더는 따로 보이되 끝나는 값을 바꾸지 않는다", async () => {
    const kept = await file("보관/a.jpg", ["보관"]);
    const passed = (relative: string, reason: string, item: "file" | "folder"): Outcome => ({ status: "skipped", path: path.join(root, relative), segments: relative.split("/"), item, reason });
    const snapshot: Snapshot = {
      inboxId: "folder-inbox",
      folders: [{ id: "folder-keep", parent_id: null, name: "보관" }],
      photos: [photo(kept, { folder_id: "folder-keep" })],
      trash: [],
    };
    const systemOnly = planOf(root, [{ kind: "photo", file: kept }]);
    systemOnly.outcomes.push(
      passed("$RECYCLE.BIN", "숨김·시스템 폴더", "folder"),
      passed("System Volume Information", "숨김·시스템 폴더", "folder"),
      passed("@eaDir", "숨김·시스템 폴더", "folder"),
      passed("__MACOSX", "숨김·시스템 폴더", "folder"),
      passed("IMG_1.AAE", "아이폰 편집 정보(.AAE)", "file"),
    );
    const calm = verify(compare(systemOnly, snapshot));
    expect(calm.rows.map((row) => row.check)).toEqual(["planned", "system", "system", "system", "system", "not_photo"]);
    expect(notOnServer(calm)).toBe(0);
    const calmSummary = verifySummary(calm, "서버: 로컬", 0);
    expect(calmSummary).toContain("시스템 폴더 4");
    expect(calmSummary).toContain("아이폰 편집 정보(.AAE) 1");
    expect(calmSummary).toContain("올릴 사진은 모두 서버에 있어요.");

    const hidden = planOf(root, [{ kind: "photo", file: kept }]);
    hidden.outcomes.push(passed(".숨긴 사진", "숨김·시스템 폴더", "folder"), passed("이상한 항목", "파일이 아니에요", "file"));
    const result = verify(compare(hidden, snapshot));
    expect(result.rows.map((row) => row.check)).toEqual(["planned", "unseen", "unseen"]);
    expect(notOnServer(result)).toBe(2);
    const summary = verifySummary(result, "서버: 로컬", 0);
    expect(summary).not.toContain("모두 서버에 있어요");
    expect(summary).toContain("안을 보지 않은 폴더·항목 2");
    expect(summary).toMatch(/모두 3 = .* \+ 안 본 폴더 2 \+ 시스템 폴더 0/);
    expect(missingRows(result).slice(1).map(([label]) => label)).toEqual(["안을 보지 않음", "안을 보지 않음"]);
  });
});
