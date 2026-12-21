/**
 * 고른 사진, 폴더, 전체를 ZIP으로 만든다. 원본은 한 장씩 받아 바로 ZIP에 흘려 쓴다.
 *
 * 순서:
 * 1. 목록을 같은 시점으로 다시 받는다. 그사이 휴지통으로 간 사진은 빼고 알린다(docs/PLAN.md "내보내기 직전에 사진을 다시 읽어요").
 * 2. 사진마다 원본을 받으며 SHA-256과 크기를 잰다. 다시 받은 목록의 그 사진 값과 다르면 ZIP에서 머리말부터 잘라 낸다.
 * 3. 전체 빼내기면 사진 옆에 정보 JSON을, 맨 끝에 `chaenpics.json`을 넣는다.
 * 4. 담은 장 수 + 뺀 장 수가 대상 장 수와 같은지 본다.
 *
 * 원본은 그 사진 id로 받은 바이트를 그 사진의 SHA-256과 견줘서만 넣는다. 한 번에 한 장만 받으므로 다른 사진의 바이트가 섞일 자리가 없다.
 */
import { createSHA256, type IHasher } from "hash-wasm";
import type { Photo } from "../api/types.ts";
import { FileLoadError } from "../files/fileLoader.ts";
import { buildLibrary, folderIdsUnder, folderPath, type Library, type LibraryLists, takenAt } from "../library/library.ts";
import { type Excluded, type ExcludedReason, INFO_SUFFIX, type Included, jsonBytes, MANIFEST_NAME, manifest, photoInfo } from "./info.ts";
import { ExportNames, shotFileName } from "./names.ts";
import { type OriginalOptions, originalChunks } from "./originals.ts";
import { type Sink, ZipWriter } from "./zip.ts";

/**
 * 무엇을 내보내나.
 * - `all`: 전체 빼내기. 원본과 정보 JSON, 목록.
 * - `folder`: 그 폴더와 하위 폴더의 사진. 원본만.
 * - `photos`: 화면에 보이던 사진(거른 폴더, 검색 결과). 원본만. 내보내기 전에 휴지통으로 간 사진을 알리려고 이름까지 받는다.
 */
export type Scope =
  { kind: "all" } | { kind: "folder"; folderId: string } | { kind: "photos"; photos: readonly Pick<Photo, "id" | "file_name">[] };

/** ZIP을 적을 곳. 크롬은 한 파일, 사파리는 `partLimit` 바이트씩 묶음으로 나눈다(`sinks.ts`). */
export type Destination = {
  partLimit: number | null;
  /** `part`는 1부터. 다 쓴 묶음은 `close`로 넘긴다. 사용자가 받을 때까지 기다려도 된다. */
  open(part: number): Promise<{ sink: Sink; close(): Promise<void> }>;
  /** 취소나 오류. 만들던 파일을 버린다. */
  abort(): Promise<void>;
};

export type Progress = { done: number; total: number; bytes: number; totalBytes: number; part: number };

export type ExportResult = {
  /** 다시 받은 목록에서 대상이 된 장 수. 담은 것과 뺀 것의 합과 같다. */
  total: number;
  included: Included[];
  excluded: Excluded[];
  parts: number;
};

export type ExportOptions = {
  scope: Scope;
  readLists: () => Promise<LibraryLists>;
  destination: Destination;
  original?: OriginalOptions;
  signal?: AbortSignal;
  onProgress?: (progress: Progress) => void;
  now?: () => Date;
};

export class FolderGoneError extends Error {
  constructor() {
    super("내보낼 폴더가 없어졌어요");
    this.name = "FolderGoneError";
  }
}

/** 대상 사진과 이미 빠진 사진. 폴더 나무 순서(맨 위부터, 앱의 폴더 순서), 폴더 안에서는 먼저 찍은 것부터다. */
export function planExport(library: Library, scope: Scope): { photos: Photo[]; gone: Excluded[] } {
  const ordered = treeOrder(library);
  if (scope.kind === "all") return { photos: ordered, gone: [] };
  if (scope.kind === "folder") {
    if (!library.folderById.has(scope.folderId)) throw new FolderGoneError();
    const ids = folderIdsUnder(library, scope.folderId);
    return { photos: ordered.filter((photo) => ids.has(photo.folder_id)), gone: [] };
  }
  const wanted = new Set(scope.photos.map((photo) => photo.id));
  return {
    photos: ordered.filter((photo) => wanted.has(photo.id)),
    gone: scope.photos
      .filter((photo) => !library.photoById.has(photo.id))
      .map((photo) => ({ photoId: photo.id, fileName: photo.file_name, reason: "gone" })),
  };
}

function treeOrder(library: Library): Photo[] {
  const rank = new Map<string, number>();
  const visit = (parentId: string | null) => {
    for (const folder of library.childrenOf.get(parentId) ?? []) {
      rank.set(folder.id, rank.size);
      visit(folder.id);
    }
  };
  visit(null);
  // 모르는 폴더에 든 사진은 맨 뒤, ZIP의 맨 위에 둔다.
  const folderRank = (photo: Photo) => rank.get(photo.folder_id) ?? rank.size;
  const compare = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);
  return library.photos.toSorted((a, b) => folderRank(a) - folderRank(b) || compare(takenAt(a), takenAt(b)) || compare(a.id, b.id));
}

export async function exportZip({
  scope,
  readLists,
  destination,
  original = {},
  signal,
  onProgress = () => {},
  now = () => new Date(),
}: ExportOptions): Promise<ExportResult> {
  const lists = await readLists();
  const library = buildLibrary(lists);
  const { photos, gone } = planExport(library, scope);
  const withInfo = scope.kind === "all";
  // 고른 사진이 모두 휴지통으로 갔으면 빈 ZIP을 만들지 않는다.
  if (photos.length === 0 && !withInfo) {
    await destination.abort();
    return { total: gone.length, included: [], excluded: gone, parts: 0 };
  }
  const exportedAt = now();
  const names = new ExportNames();
  if (withInfo) names.reserve(MANIFEST_NAME);

  const included: Included[] = [];
  const excluded: Excluded[] = [...gone];
  const totalBytes = photos.reduce((sum, photo) => sum + photo.bytes, 0);
  let doneBytes = 0;
  let part = 1;
  let current = await openPart(part);
  /** 사진마다 새로 만들지 않고 하나를 다시 쓴다. */
  const sha256 = await createSHA256();

  async function openPart(number: number) {
    const opened = await destination.open(number);
    return { ...opened, zip: new ZipWriter(opened.sink, exportedAt) };
  }

  const report = () =>
    onProgress({ done: included.length + excluded.length - gone.length, total: photos.length, bytes: doneBytes, totalBytes, part });

  try {
    report();
    for (const photo of photos) {
      signal?.throwIfAborted();
      // 묶음이 넘치면 다음 묶음으로. 한 장이 한도보다 크면 그 장만 든 묶음이 된다.
      if (destination.partLimit !== null && current.zip.count > 0 && current.zip.offset + photo.bytes > destination.partLimit) {
        await current.zip.finish();
        await current.close();
        part += 1;
        current = await openPart(part);
      }
      const directory = names.directory(folderPath(library, photo.folder_id));
      const path = names.file(shotFileName(photo), directory, withInfo ? [INFO_SUFFIX] : []);
      const reason = await addOriginal(current.zip, sha256, photo, path, { ...original, signal });
      doneBytes += photo.bytes;
      if (reason !== null) {
        excluded.push({ photoId: photo.id, fileName: photo.file_name, reason });
        report();
        continue;
      }
      if (withInfo) await current.zip.add(path + INFO_SUFFIX, jsonBytes(photoInfo(library, photo)));
      included.push({ photo, path, part });
      report();
    }
    signal?.throwIfAborted();
    if (included.length + excluded.length !== photos.length + gone.length) {
      throw new Error(`담은 ${included.length}장과 뺀 ${excluded.length}장의 합이 대상 ${photos.length + gone.length}장과 달라요`);
    }
    if (withInfo) {
      const days = lists.memos.filter((memo) => memo.target_kind === "day");
      const list = manifest({ library, days, exportedAt, included, excluded, parts: part });
      await current.zip.add(MANIFEST_NAME, jsonBytes(list));
    }
    // 마지막 묶음의 사진이 모두 빠졌으면 빈 ZIP을 넘기지 않는다.
    if (current.zip.count === 0) {
      await destination.abort();
      part -= 1;
    } else {
      await current.zip.finish();
      await current.close();
    }
  } catch (error) {
    await destination.abort().catch(() => {});
    throw error;
  }
  return { total: photos.length + gone.length, included, excluded, parts: part };
}

/**
 * 원본 한 장을 ZIP에 쓴다. 넣지 못했으면 그 이유를 주고, ZIP은 이 장을 쓰기 전과 같다.
 * 취소는 이유가 아니라 그대로 던진다.
 */
async function addOriginal(
  zip: ZipWriter,
  sha256: IHasher,
  photo: Photo,
  path: string,
  options: OriginalOptions,
): Promise<ExcludedReason | null> {
  sha256.init();
  let written = 0;
  await zip.begin(path, photo.bytes);
  try {
    for await (const chunk of originalChunks(photo.id, options)) {
      // 기록보다 크면 더 받지 않는다. 머리말에 적은 크기를 넘겨 쓰지 않게.
      if (written + chunk.length > photo.bytes) {
        await zip.drop();
        return "damaged";
      }
      sha256.update(chunk);
      written += chunk.length;
      await zip.append(chunk);
    }
  } catch (error) {
    await zip.drop();
    if (options.signal?.aborted) throw error;
    return error instanceof FileLoadError && (error.problem === "photo_not_found" || error.problem === "file_missing")
      ? error.problem
      : "failed";
  }
  if (written !== photo.bytes || sha256.digest("hex") !== photo.sha256.toLowerCase()) {
    await zip.drop();
    return "damaged";
  }
  await zip.keep();
  return null;
}
