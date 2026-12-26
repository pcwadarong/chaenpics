// 맥의 백업 폴더와 서버의 사진 목록을 견준다. 파일을 읽거나 서버에 묻는 일은 verify-backup.ts가 하고, 여기는 값만 다룬다.
// 견주는 것은 키가 내용 해시인 원본(originals/)과 라이브 포토의 영상(live/)이다. 썸네일(thumbs/)은 원본에서 다시 만들 수 있어 보지 않는다.

/** 백업 폴더에서 보는 맨 위 폴더. scripts/backup.sh의 content_hash_prefixes와 같다(test/verifyBackup.test.ts가 확인한다). */
export const CHECKED_PREFIXES = ["originals", "live"] as const;

/** `GET /photos`, `GET /photos/trash`의 한 장에서 쓰는 칸. */
export type ServerPhoto = {
  id: string;
  sha256: string;
  bytes: number;
  r2_key: string;
  live_video_key: string | null;
};

/** 백업에 있어야 할 파일 하나. 라이브 영상은 서버가 크기를 주지 않아 `bytes`가 없고, 해시는 키의 이름에서 읽는다. */
export type ExpectedFile = {
  key: string;
  sha256: string | null;
  bytes: number | null;
  photo_ids: string[];
};

/** 백업 폴더의 파일 하나. `key`는 백업 폴더 아래의 경로를 `/`로 이은 것으로, R2의 키와 같은 모양이다. */
export type DiskFile = { key: string; bytes: number; sha256: string };

export type Report = {
  /** 서버 목록에 있어 백업에 있어야 할 파일 수 */
  expected: number;
  ok: number;
  missing: ExpectedFile[];
  different: { expected: ExpectedFile; actual: DiskFile }[];
  /** 서버 목록에 없는 백업 파일. 완전히 지운 사진처럼 일부러 남긴 것이 대부분이다. 이름의 해시와 내용이 다르면 `name_matches`가 false다 */
  extras: { file: DiskFile; name_matches: boolean | null }[];
};

const HASH_IN_KEY = /^(?:originals|live)\/([0-9a-f]{64})\.[^/]+$/;

/** `originals/{sha256}.{ext}`, `live/{sha256}.mov`에서 해시를 읽는다. 모양이 다르면 `null`이다. */
export const hashFromKey = (key: string): string | null => HASH_IN_KEY.exec(key)?.[1] ?? null;

/**
 * 서버의 사진들이 백업에 남겼어야 할 파일. 휴지통 사진도 넣는다. 완전히 지우기 전까지는 R2에 있고 되살릴 수 있는 사진이다.
 * 같은 영상을 여러 장이 가리키면 파일은 하나로 센다.
 */
export function expectedFiles(photos: ServerPhoto[]): ExpectedFile[] {
  const files = new Map<string, ExpectedFile>();
  const add = (key: string, sha256: string | null, bytes: number | null, photoId: string) => {
    const known = files.get(key);
    if (known) known.photo_ids.push(photoId);
    else files.set(key, { key, sha256, bytes, photo_ids: [photoId] });
  };
  for (const photo of photos) {
    add(photo.r2_key, photo.sha256, photo.bytes, photo.id);
    if (photo.live_video_key !== null) add(photo.live_video_key, hashFromKey(photo.live_video_key), null, photo.id);
  }
  return [...files.values()];
}

/** 크기를 먼저 본다. 크기가 다르면 해시를 볼 것도 없이 다른 파일이다. */
const sameContent = (expected: ExpectedFile, actual: DiskFile) =>
  (expected.bytes === null || expected.bytes === actual.bytes) && (expected.sha256 === null || expected.sha256 === actual.sha256);

export function compareBackup(expected: ExpectedFile[], disk: DiskFile[]): Report {
  const onDisk = new Map(disk.map((file) => [file.key, file]));
  const report: Report = { expected: expected.length, ok: 0, missing: [], different: [], extras: [] };
  for (const file of expected) {
    const actual = onDisk.get(file.key);
    if (!actual) report.missing.push(file);
    else if (!sameContent(file, actual)) report.different.push({ expected: file, actual });
    else report.ok += 1;
  }
  const expectedKeys = new Set(expected.map((file) => file.key));
  for (const file of onDisk.values()) {
    if (expectedKeys.has(file.key)) continue;
    const named = hashFromKey(file.key);
    report.extras.push({ file, name_matches: named === null ? null : named === file.sha256 });
  }
  const byKey = (a: { key: string }, b: { key: string }) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
  report.missing.sort(byKey);
  report.different.sort((a, b) => byKey(a.expected, b.expected));
  report.extras.sort((a, b) => byKey(a.file, b.file));
  return report;
}

/** 빠지거나 다른 파일, 이름과 내용이 다른 여분이 있으면 백업을 믿을 수 없다. 이름이 맞는 여분은 문제가 아니다. */
export const hasProblems = (report: Report) =>
  report.missing.length > 0 || report.different.length > 0 || report.extras.some((extra) => extra.name_matches === false);

const ids = (file: ExpectedFile) => file.photo_ids.join(", ");

/** 사람이 읽을 결과. 문제가 있는 줄은 키와 사진 id를 함께 보여준다. 읽는 법은 docs/BACKUP.md "결과 읽는 법"에 있다. */
export function formatReport(report: Report): string {
  const lines = [
    `서버 목록의 파일 ${report.expected}개 중 ${report.ok}개가 백업과 같아요.`,
    `빠진 것 ${report.missing.length}개, 다른 것 ${report.different.length}개, 서버에 없는 여분 ${report.extras.length}개.`,
  ];
  if (report.missing.length > 0) {
    lines.push("", "[빠진 것] 서버에는 있는데 백업 폴더에 없어요.");
    for (const file of report.missing) lines.push(`  ${file.key}  사진 ${ids(file)}`);
  }
  if (report.different.length > 0) {
    lines.push("", "[다른 것] 같은 이름인데 내용이 달라요. 백업 폴더의 파일을 지우거나 덮어쓰지 말고 먼저 봐 주세요.");
    for (const { expected, actual } of report.different) {
      const why =
        expected.bytes !== null && expected.bytes !== actual.bytes
          ? `크기 서버 ${expected.bytes} / 백업 ${actual.bytes}`
          : `SHA-256 서버 ${expected.sha256} / 백업 ${actual.sha256}`;
      lines.push(`  ${expected.key}  사진 ${ids(expected)}  ${why}`);
    }
  }
  if (report.extras.length > 0) {
    lines.push("", "[여분] 서버 목록에 없는 백업 파일이에요. 완전히 지운 사진, 끈 라이브 영상이면 일부러 남긴 것이라 그대로 둬요.");
    for (const { file, name_matches } of report.extras) {
      const note = name_matches === false ? "  이름의 해시와 내용이 달라요" : name_matches === null ? "  이름이 해시 모양이 아니에요" : "";
      lines.push(`  ${file.key}${note}`);
    }
  }
  lines.push("", hasProblems(report) ? "백업에 문제가 있어요. docs/BACKUP.md \"결과 읽는 법\"을 봐 주세요." : "백업이 서버 목록과 맞아요.");
  return lines.join("\n");
}
