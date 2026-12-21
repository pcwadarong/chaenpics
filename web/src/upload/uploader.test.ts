import { describe, expect, it } from "vitest";
import { ApiError } from "../api/client.ts";
import { UndecodableError } from "./media.ts";
import type { Accepted } from "./sniff.ts";
import { sortFiles, type UploadDeps, uploadFile } from "./uploader.ts";

const JPEG: Accepted = { ok: true, mime: "image/jpeg", extension: "jpg", kind: "photo" };
const SHA = "a".repeat(64);
const MD5 = "b".repeat(32);
const signed = (name: string) => ({
  method: "PUT",
  url: `/cdn-cgi/local/r2/${name}?X-Amz-Signature=secret`,
  headers: { "if-none-match": "*" },
});

/** 목 파일. 실제 사진은 쓰지 않는다. */
const file = (name = "IMG_1.jpg", bytes = [0xff, 0xd8, 0xff, 0x00]) =>
  new File([new Uint8Array(bytes)], name, { lastModified: Date.UTC(2026, 11, 1) });

function fakes(answers: { uploads?: unknown; photos?: unknown; putStatus?: (url: string) => number } = {}) {
  const posts: { path: string; body: Record<string, unknown> }[] = [];
  const puts: { url: string; headers: Record<string, string>; body: Blob }[] = [];
  const thumbs = { thumb_sm: new Blob(["sm"]), thumb_lg: new Blob(["lg"]) };
  const deps: UploadDeps = {
    client: {
      postJson: async <T>(path: string, body: unknown) => {
        posts.push({ path, body: body as Record<string, unknown> });
        const answer = path === "/uploads" ? answers.uploads : answers.photos;
        if (answer instanceof Error) throw answer;
        return answer as T;
      },
    },
    put: async (url, init) => {
      puts.push({ url, headers: init.headers, body: init.body });
      return { status: answers.putStatus?.(url) ?? 200 };
    },
    prepare: async () => ({ width: 4032, height: 3024, durationMs: null, thumbs }),
    hash: async () => ({ sha256: SHA, md5: MD5 }),
    takenAt: () => ({ taken_at_original: "2026-12-01T00:00:00Z", tz_offset: 540 }),
  };
  return { deps, posts, puts, thumbs };
}

const allUploads = { status: "upload", uploads: { original: signed("original"), thumb_sm: signed("sm"), thumb_lg: signed("lg") } };

describe("uploadFile", () => {
  it("썸네일 둘과 원본을 받은 주소와 헤더 그대로 올리고 받은 편지함에 기록한다", async () => {
    const { deps, posts, puts, thumbs } = fakes({ uploads: allUploads, photos: { id: "p1", deleted_at: null } });
    const original = file();

    const outcome = await uploadFile(original, JPEG, "folder-inbox", deps);

    expect(outcome).toEqual({ status: "uploaded", photo: { id: "p1", deleted_at: null } });
    expect(posts[0]).toEqual({ path: "/uploads", body: { sha256: SHA, file_name: "IMG_1.jpg" } });
    expect(puts.map(({ url, body }) => [url, body])).toEqual([
      [signed("sm").url, thumbs.thumb_sm],
      [signed("lg").url, thumbs.thumb_lg],
      [signed("original").url, original],
    ]);
    expect(puts.every(({ headers }) => headers["if-none-match"] === "*")).toBe(true);
    expect(posts[1]).toEqual({
      path: "/photos",
      body: {
        sha256: SHA,
        file_name: "IMG_1.jpg",
        folder_id: "folder-inbox",
        mime: "image/jpeg",
        bytes: 4,
        md5: MD5,
        width: 4032,
        height: 3024,
        duration_ms: null,
        kind: "photo",
        favorite: false,
        film_stock: null,
        roll_no: null,
        taken_at_original: "2026-12-01T00:00:00Z",
        tz_offset: 540,
        taken_at_override: null,
        lat: null,
        lng: null,
        location_override: null,
        place_name: null,
        source: "photo_library",
        source_asset_id: null,
        exif_json: null,
      },
    });
  });

  it("내용과 다른 확장자는 고쳐서 서버에 보낸다", async () => {
    const { deps, posts } = fakes({ uploads: allUploads, photos: { id: "p1", deleted_at: null } });
    await uploadFile(file("사진.png"), JPEG, "folder-inbox", deps);
    expect(posts.map(({ body }) => body.file_name)).toEqual(["사진.jpg", "사진.jpg"]);
  });

  it("이미 기록된 사진이면 아무것도 올리지 않고, 휴지통에 있는지 알린다", async () => {
    const { deps, posts, puts } = fakes({ uploads: { status: "exists", photo: { id: "p0", deleted_at: "2026-12-01T00:00:00Z" } } });
    expect(await uploadFile(file(), JPEG, "folder-inbox", deps)).toEqual({ status: "exists", inTrash: true });
    expect(puts).toEqual([]);
    expect(posts.map(({ path }) => path)).toEqual(["/uploads"]);
  });

  it("이미 올라간 파일(null)은 건너뛰고, 412는 같은 파일이 있다는 뜻이라 성공으로 본다", async () => {
    const { deps, puts } = fakes({
      uploads: { status: "upload", uploads: { original: signed("original"), thumb_sm: null, thumb_lg: signed("lg") } },
      photos: { id: "p1", deleted_at: null },
      putStatus: (url) => (url.includes("original") ? 412 : 200),
    });
    expect((await uploadFile(file(), JPEG, "folder-inbox", deps)).status).toBe("uploaded");
    expect(puts.map(({ url }) => url)).toEqual([signed("lg").url, signed("original").url]);
  });

  it("PUT이 실패하면 기록하지 않고, 이유에 서명된 주소를 담지 않는다", async () => {
    const { deps, posts } = fakes({ uploads: allUploads, putStatus: (url) => (url.includes("original") ? 403 : 200) });
    const outcome = await uploadFile(file(), JPEG, "folder-inbox", deps);
    expect(outcome.status).toBe("failed");
    expect(JSON.stringify(outcome)).not.toContain("Signature");
    expect(posts.map(({ path }) => path)).toEqual(["/uploads"]);
  });

  it("기록 뒤 휴지통에 있는 사진이면 올렸다고 하지 않는다", async () => {
    const { deps } = fakes({ uploads: allUploads, photos: { id: "p0", deleted_at: "2026-12-01T00:00:00Z" } });
    expect(await uploadFile(file(), JPEG, "folder-inbox", deps)).toEqual({ status: "exists", inTrash: true });
  });

  it.each([
    [new ApiError(409, "original_mismatch", {}), "서버에 있는 원본이 이 파일과 달라요"],
    [new ApiError(409, "photo_purging", {}), "지우는 중"],
    [new TypeError("Failed to fetch"), "서버에 닿지 못했어요"],
  ])("실패는 던지지 않고 장별 이유로 돌려준다: %s", async (error, reason) => {
    const { deps } = fakes({ uploads: allUploads, photos: error });
    const outcome = await uploadFile(file(), JPEG, "folder-inbox", deps);
    expect(outcome).toEqual({ status: "failed", reason: expect.stringContaining(reason) });
  });

  it("브라우저가 열지 못하면 해시도 계산하지 않고 폰에서 올리라고 한다", async () => {
    const { deps, posts } = fakes();
    let hashed = false;
    deps.prepare = async () => {
      throw new UndecodableError("photo");
    };
    deps.hash = async () => {
      hashed = true;
      return { sha256: SHA, md5: MD5 };
    };
    expect(await uploadFile(file(), JPEG, "folder-inbox", deps)).toEqual({
      status: "failed",
      reason: expect.stringContaining("폰에서 올려 주세요"),
    });
    expect(hashed).toBe(false);
    expect(posts).toEqual([]);
  });
});

describe("sortFiles", () => {
  it("앞부분으로 올릴 것과 거절할 것을 나눈다", async () => {
    const heic = file("IMG_2.jpg", [0, 0, 0, 24, ...[..."ftypheic"].map((char) => char.charCodeAt(0))]);
    const sorted = await sortFiles([file(), heic, file("notes.txt", [0x68, 0x69])]);
    expect(sorted.accepted.map(({ file }) => file.name)).toEqual(["IMG_1.jpg"]);
    expect(sorted.rejected.map(({ file, reason }) => [file.name, reason.includes("폰에서 올려 주세요")])).toEqual([
      ["IMG_2.jpg", true],
      ["notes.txt", false],
    ]);
  });
});
