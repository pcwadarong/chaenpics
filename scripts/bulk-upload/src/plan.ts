/**
 * 고른 맨 위 폴더를 훑어 올릴 계획을 만든다. 서버에 닿지 않고 원본은 읽기만 한다(`source.ts`).
 *
 * D:\사진\IMG_9.JPG                  → 받은 편지함
 * D:\사진\여행\2024.10 제주\1.HEIC     → 여행 / 2024.10 제주
 * D:\사진\받은 편지함\2.JPG            → 받은 편지함 (하위 폴더는 만들 수 없어 못 올림)
 *
 * 맨 위 폴더 자체는 앱 폴더가 되지 않는다. 올릴 파일이 하나도 없는 폴더는 만들지 않는다.
 */
import { createHash } from "node:crypto";
import { type DetectedFormat, detectFormat, SNIFF_BYTES } from "../../../web/src/upload/format.ts";
import { chooseHome, comparePaths } from "./home.ts";
import { folderName } from "./names.ts";
import type { Meta, MetadataSummary } from "./metadata.ts";
import type { PathApi } from "./paths.ts";
import type { Source } from "./source.ts";

/** R2에 한 번의 요청으로 올릴 수 있는 크기(5GiB에서 5MiB를 뺀 값). API에 나눠 올리기가 없어서 넘는 파일은 올릴 수 없다. */
export const MAX_FILE_BYTES = 5 * 1024 ** 3 - 5 * 1024 ** 2;

/** 썸네일을 만들 수 있어 올리는 형식. WebM은 앱이 재생하지 못해 받지 않는다. */
const UPLOADABLE = new Set<DetectedFormat["format"]>(["jpeg", "png", "gif", "webp", "avif", "heif", "mov", "mp4", "tiff", "raw"]);

/** 앱 폴더 경로. 서버 규칙으로 맞춘 이름들이다. 빈 배열이면 받은 편지함이다. */
export type AppPath = readonly string[];

export type PlannedFile = {
  path: string;
  /** 맨 위 폴더부터의 경로. 컴퓨터에 적힌 그대로이고 마지막이 파일 이름이다. */
  segments: readonly string[];
  folder: AppPath;
  size: number;
  mtimeMs: number;
  format: DetectedFormat;
  sha256: string;
  md5: string;
};

export type Outcome =
  /** `meta`는 사진 정보를 읽은 뒤(`metadata.ts`) 붙는다. */
  | ({ status: "upload"; meta?: Meta } & PlannedFile)
  /** 라이브 포토의 영상. 따로 기록하지 않고 `photoPath`의 사진과 함께 올린다. */
  | ({ status: "live_video"; photoPath: string } & PlannedFile)
  /** 같은 내용의 파일이 다른 곳에 있어 그쪽에 넣는다. */
  | ({ status: "duplicate"; keptPath: string } & PlannedFile)
  /** 사진인데 올릴 수 없다. 소유자가 봐야 한다. */
  | ({ status: "rejected" } & Passed)
  /** 사진이 아니라서 건너뛴다(숨김 파일, 옆에 붙는 정보 파일). */
  | ({ status: "skipped" } & Passed)
  /**
   * 링크나 클라우드 파일이라 열지 않았다. 안에 사진이 있을 수 있어 소유자가 봐야 한다.
   * `target`은 진짜 링크가 가리키는 곳이고, OneDrive 클라우드 파일 같은 그 밖의 재분석 지점이면 `null`이다.
   */
  | ({ status: "unfollowed"; target: string | null } & Passed);

/** 올리지 않는 항목. `item`이 "folder"면 폴더째라 안의 파일 수는 세지 않았다. */
export type Passed = { path: string; segments: readonly string[]; item: "file" | "folder"; reason: string };

export type AppFolder = {
  names: AppPath;
  /** 이 앱 폴더가 된 컴퓨터 폴더들. 둘 이상이면 이름을 맞추자 같아져 합친 것이다. */
  sources: string[];
  /** 이 폴더에 바로 든 올릴 파일 수. */
  files: number;
};

export type Plan = {
  root: string;
  /** 받은 편지함으로 가는 컴퓨터 폴더. 맨 위 폴더와 맨 위의 "받은 편지함" 폴더(공백, 자모 변형 포함)다. */
  inboxSources: string[];
  outcomes: Outcome[];
  /** 만들 앱 폴더. 올릴 파일이 있는 폴더와 그 위 폴더만, 위에서부터. */
  folders: AppFolder[];
  /** 사진 정보를 읽은 뒤의 짝, 테이크아웃 수. */
  metadata?: MetadataSummary;
};

export type PlanOptions = {
  path: PathApi;
  source: Source;
  /** 앱의 받은 편지함 이름. 맨 위에 같은 이름의 폴더가 있으면 그 안의 파일은 받은 편지함으로 간다. */
  inboxName?: string;
  onProgress?: (done: number, path: string) => void;
};

export const INBOX_NAME = "받은 편지함";

/** 따라 들어가지 않는 폴더. 휴지통, 시스템, NAS와 맥이 만드는 폴더다. 소문자로 비교한다. */
export const SKIPPED_DIRS = new Set(["$recycle.bin", "system volume information", "@eadir", "__macosx"]);
/** 사진이 아니라서 건너뛰는 파일. 이름(소문자)이나 확장자로 본다. */
const SKIPPED_FILES = new Set(["desktop.ini", "thumbs.db"]);
const SIDECAR_EXTENSIONS: Readonly<Record<string, string>> = {
  json: "정보 파일(.json)",
  aae: "아이폰 편집 정보(.AAE)",
  xmp: "편집 정보(.xmp)",
  lnk: "바로 가기",
  ini: "설정 파일",
};

type Target = { ok: true; folder: AppPath } | { ok: false; reason: string };

export async function makePlan(rootPath: string, options: PlanOptions): Promise<Plan> {
  const { path: p, source } = options;
  const inboxName = folderName(options.inboxName ?? INBOX_NAME);
  const outcomes: Outcome[] = [];
  const sourcesOf = new Map<string, Set<string>>();
  const inboxSources: string[] = [];
  let done = 0;

  /** 컴퓨터 폴더의 경로(맨 위 아래)를 앱 폴더로. 이름 하나라도 쓸 수 없으면 그 아래 파일은 못 올린다. */
  const targetOf = (dirSegments: readonly string[]): Target => {
    const names: string[] = [];
    for (const [index, raw] of dirSegments.entries()) {
      const name = folderName(raw);
      if (!name.ok) return { ok: false, reason: `폴더 이름 "${raw}"을 앱에서 쓸 수 없어요: ${name.reason}` };
      names.push(name.name);
      if (index === 0 && inboxName.ok && name.name === inboxName.name) {
        if (dirSegments.length > 1) return { ok: false, reason: `${inboxName.name}에는 하위 폴더를 만들 수 없어요` };
        return { ok: true, folder: [] };
      }
    }
    return { ok: true, folder: names };
  };

  const visit = async (dir: string, dirSegments: readonly string[]): Promise<void> => {
    let entries;
    try {
      entries = await source.list(dir);
    } catch {
      outcomes.push({ status: "rejected", path: dir, segments: dirSegments, item: "folder", reason: "폴더를 읽지 못했어요" });
      return;
    }
    // 같은 폴더도 컴퓨터마다 목록 순서가 달라서, 이름순으로 돌아 결과를 늘 같게 한다.
    entries.sort((a, b) => (a.name.normalize("NFC") < b.name.normalize("NFC") ? -1 : 1));
    const target = targetOf(dirSegments);
    if (target.ok && target.folder.length === 0) inboxSources.push(dir);
    else if (target.ok) {
      const key = JSON.stringify(target.folder);
      sourcesOf.set(key, (sourcesOf.get(key) ?? new Set()).add(dir));
    }
    for (const entry of entries) {
      const full = p.join(dir, entry.name);
      const segments = [...dirSegments, entry.name];
      const lower = entry.name.toLowerCase();
      if (entry.type === "link") {
        // 파일은 열지 않고 링크 정보만 본다. 클라우드 파일을 열면 내려받기가 시작된다.
        const linkTarget = await source.linkTarget(full);
        outcomes.push(
          linkTarget === null
            ? { status: "unfollowed", path: full, segments, item: "file", target: null, reason: "클라우드 파일이나 특수 항목이라 열지 않았어요(OneDrive 같은 곳)" }
            : { status: "unfollowed", path: full, segments, item: "file", target: linkTarget, reason: `링크라 따라가지 않았어요(→ ${linkTarget})` },
        );
      } else if (entry.type === "dir") {
        if (entry.name.startsWith(".") || SKIPPED_DIRS.has(lower)) {
          outcomes.push({ status: "skipped", path: full, segments, item: "folder", reason: "숨김·시스템 폴더" });
        } else {
          await visit(full, segments);
        }
      } else if (entry.type === "file") {
        const extension = /\.([^.]+)$/.exec(lower)?.[1] ?? "";
        const sidecar = SIDECAR_EXTENSIONS[extension];
        if (entry.name.startsWith(".") || SKIPPED_FILES.has(lower)) {
          outcomes.push({ status: "skipped", path: full, segments, item: "file", reason: "숨김·시스템 파일" });
        } else if (sidecar !== undefined) {
          outcomes.push({ status: "skipped", path: full, segments, item: "file", reason: sidecar });
        } else if (!target.ok) {
          outcomes.push({ status: "rejected", path: full, segments, item: "file", reason: target.reason });
        } else {
          outcomes.push(await planFile(source, full, segments, target.folder));
          options.onProgress?.(++done, full);
        }
      } else {
        outcomes.push({ status: "skipped", path: full, segments, item: "file", reason: "파일이 아니에요" });
      }
    }
  };

  await visit(rootPath, []);
  const resolved = resolveDuplicates(outcomes);
  return { root: rootPath, inboxSources, outcomes: resolved, folders: foldersOf(resolved, sourcesOf) };
}

async function planFile(source: Source, file: string, segments: readonly string[], folder: AppPath): Promise<Outcome> {
  const rejected = (reason: string): Outcome => ({ status: "rejected", path: file, segments, item: "file", reason });
  let size: number;
  let mtimeMs: number;
  try {
    ({ size, mtimeMs } = await source.stat(file));
  } catch {
    return rejected("파일을 읽지 못했어요");
  }
  if (size === 0) return rejected("빈 파일이에요");
  if (size > MAX_FILE_BYTES) return rejected("5GB가 넘어 올릴 수 없어요");

  const sha256 = createHash("sha256");
  const md5 = createHash("md5");
  const head = new Uint8Array(SNIFF_BYTES);
  let headLength = 0;
  let read = 0;
  try {
    await source.read(file, (chunk) => {
      if (headLength < SNIFF_BYTES) {
        const take = chunk.subarray(0, SNIFF_BYTES - headLength);
        head.set(take, headLength);
        headLength += take.length;
      }
      sha256.update(chunk);
      md5.update(chunk);
      read += chunk.length;
    });
  } catch {
    return rejected("파일을 읽지 못했어요");
  }
  // 해시를 만드는 사이에 파일이 바뀌었으면 해시가 섞인다. 크기가 같은 채로 고쳐 쓰는 경우(EXIF 고치기, 동기화 앱)도 있어
  // 읽은 바이트 수와 함께 다시 잰 크기와 고친 시각을 본다.
  if (read !== size) return rejected("읽는 동안 파일이 바뀌었어요");
  try {
    const after = await source.stat(file);
    if (after.size !== size || after.mtimeMs !== mtimeMs) return rejected("읽는 동안 파일이 바뀌었어요");
  } catch {
    return rejected("파일을 읽지 못했어요");
  }

  const fileName = segments.at(-1)!;
  const format = detectFormat(head.subarray(0, headLength), fileName);
  if (format === null) return rejected("사진이나 영상으로 읽을 수 없는 파일이에요");
  if (!UPLOADABLE.has(format.format)) return rejected(`${format.format.toUpperCase()}는 앱에서 열 수 없어요`);
  return { status: "upload", path: file, segments, folder, size, mtimeMs, format, sha256: sha256.digest("hex"), md5: md5.digest("hex") };
}

/** 같은 내용의 파일은 `chooseHome`이 고른 하나만 올리고 나머지는 어디로 갔는지 남긴다. */
function resolveDuplicates(outcomes: Outcome[]): Outcome[] {
  const bySha = new Map<string, PlannedFile[]>();
  for (const outcome of outcomes) {
    if (outcome.status !== "upload") continue;
    bySha.set(outcome.sha256, [...(bySha.get(outcome.sha256) ?? []), outcome]);
  }
  return outcomes.map((outcome) => {
    if (outcome.status !== "upload") return outcome;
    const copies = bySha.get(outcome.sha256)!;
    if (copies.length === 1) return outcome;
    const home = chooseHome(copies);
    return home === outcome ? outcome : { ...outcome, status: "duplicate", keptPath: home.path };
  });
}

function foldersOf(outcomes: Outcome[], sourcesOf: Map<string, Set<string>>): AppFolder[] {
  const folders = new Map<string, AppFolder>();
  for (const outcome of outcomes) {
    if (outcome.status !== "upload") continue;
    for (let depth = 1; depth <= outcome.folder.length; depth++) {
      const names = outcome.folder.slice(0, depth);
      const key = JSON.stringify(names);
      const folder = folders.get(key) ?? { names, sources: [...(sourcesOf.get(key) ?? [])], files: 0 };
      if (depth === outcome.folder.length) folder.files++;
      folders.set(key, folder);
    }
  }
  return [...folders.values()].sort((a, b) => comparePaths(a.names, b.names));
}
