/**
 * 전체 빼내기에 함께 넣는 JSON. 이 앱을 안 쓰게 돼도 정리한 것이 남게 한다(docs/PLAN.md "전체 데이터 빼내기").
 *
 * - 사진마다 원본 옆에 `<파일 이름>.json`: 날짜 수정, 태그, 메모, 링크, 롤 정보, 위치, 라이브 영상의 경로, 편집(`edit`).
 * - 맨 위에 `chaenpics.json`: 몇 장을 담고 몇 장을 왜 뺐는지, 라이브 영상을 몇 개 담고 왜 뺐는지, 폴더 나무, 하루 메모.
 *
 * 키는 서버의 이름을 그대로 쓴다. 다시 가져오는 코드가 생기면 api/README.md와 바로 맞춰 볼 수 있다.
 */
import type { Folder, Memo, Photo } from "../api/types.ts";
import { chipOrder, folderPath, type Library, type LibraryLists } from "../library/library.ts";
import { localClock, offsetText } from "./names.ts";

export const MANIFEST_NAME = "chaenpics.json";
export const INFO_SUFFIX = ".json";

/**
 * 사진 한 장의 정보. `taken_at_local`은 찍은 곳의 시각이라 사람이 읽기 쉽게 따로 적는다.
 * `live_video`는 함께 담은 라이브 영상이고, 라이브 포토가 아니거나 영상을 담지 못했으면 `null`이다(이유는 `chaenpics.json`).
 */
export function photoInfo(library: Library, photo: Photo, video: IncludedVideo | null = null) {
  const folders = folderPath(library, photo.folder_id);
  const tags = [...(library.tagIdsByPhoto.get(photo.id) ?? [])]
    .flatMap((id) => library.tagById.get(id) ?? [])
    .toSorted((a, b) => chipOrder(a.kind) - chipOrder(b.kind) || a.name.localeCompare(b.name, "ko"));
  return {
    id: photo.id,
    file_name: photo.file_name,
    sha256: photo.sha256,
    mime: photo.mime,
    bytes: photo.bytes,
    width: photo.width,
    height: photo.height,
    duration_ms: photo.duration_ms,
    kind: photo.kind,
    favorite: photo.favorite,
    folder_id: photo.folder_id,
    folder_path: folders.map((folder) => folder.name),
    taken_at_original: photo.taken_at_original,
    taken_at_override: photo.taken_at_override,
    tz_offset: photo.tz_offset,
    taken_at_local: `${localClock(photo)}${offsetText(photo.tz_offset)}`,
    lat: photo.lat,
    lng: photo.lng,
    location_override: photo.location_override,
    place_name: photo.place_name,
    film_stock: photo.film_stock,
    roll_no: photo.roll_no,
    tags: tags.map((tag) => ({ id: tag.id, kind: tag.kind, name: tag.name, status: tag.status })),
    memos: (library.memosByPhoto.get(photo.id) ?? []).map((memo) => ({ id: memo.id, body: memo.body, updated_at: memo.updated_at })),
    links: (library.linksByPhoto.get(photo.id) ?? []).map((link) => ({ id: link.id, url: link.url, label: link.label, app: link.app })),
    source: photo.source,
    imported_at: photo.imported_at,
    live_video: video === null ? null : { path: video.path, sha256: video.sha256, bytes: video.bytes },
    // 편집은 원본에 입히지 않고 담는다. 서버가 정규화한 글자 그대로라, 앱을 안 쓰게 돼도 docs/PHOTO_EDIT.md의 식으로 다시 그릴 수 있다.
    // 웹이 모르는 버전이어도 그대로 남긴다. 0016 전의 서버라 값이 없으면 null이다.
    edit: photo.edit_json ?? null,
    edited_from_id: photo.edited_from_id ?? null,
  };
}

export type ExcludedReason = "gone" | "moved" | "photo_not_found" | "file_missing" | "damaged" | "failed";

/** 왜 빠졌는지. 화면과 `chaenpics.json`에 같은 글을 쓴다. */
export const EXCLUDED_TEXT: Record<ExcludedReason, string> = {
  gone: "내보내기 전에 휴지통으로 갔거나 지워졌어요",
  moved: "내보내기 전에 이 폴더 밖으로 옮겨졌어요",
  photo_not_found: "받는 사이에 휴지통으로 갔거나 지워졌어요",
  file_missing: "서버에 원본 파일이 없어요",
  damaged: "받은 원본이 서버에 기록된 SHA-256이나 크기와 달라요",
  failed: "원본을 받지 못했어요",
};

export type Included = { photo: Photo; path: string; part: number };
export type Excluded = { photoId: string; fileName: string; reason: ExcludedReason };

/** 라이브 영상을 넣지 못한 이유. `photo_excluded`는 사진을 넣지 못해 영상도 받지 않은 것이다. */
export type ExcludedVideoReason = "photo_excluded" | "video_gone" | "file_missing" | "damaged" | "failed";

export const EXCLUDED_VIDEO_TEXT: Record<ExcludedVideoReason, string> = {
  photo_excluded: "사진을 넣지 못해 영상도 넣지 않았어요",
  video_gone: "받는 사이에 라이브를 껐거나 사진이 지워졌어요",
  file_missing: "서버에 영상 파일이 없어요",
  damaged: "받은 영상이 서버에 기록된 SHA-256과 달라요",
  failed: "라이브 영상을 받지 못했어요",
};

/** 담은 라이브 영상. `sha256`은 서버의 영상 키에서 읽은 값이고 받은 바이트와 같다. 서버는 영상의 크기를 적어 두지 않아 `bytes`는 받은 크기다. */
export type IncludedVideo = { photoId: string; path: string; sha256: string; bytes: number; part: number };
export type ExcludedVideo = { photoId: string; fileName: string; reason: ExcludedVideoReason };
export type LiveVideos = { total: number; included: IncludedVideo[]; excluded: ExcludedVideo[] };

export function manifest({
  library,
  lists,
  days,
  exportedAt,
  seen,
  added,
  server,
  included,
  excluded,
  live,
  parts,
}: {
  library: Library;
  lists: LibraryLists;
  days: readonly Memo[];
  exportedAt: Date;
  /** 시트를 열 때 본 장 수와 그 뒤 새로 들어온 장 수. `seen + added = included + excluded`. */
  seen: number;
  added: number;
  /** 다시 읽은 서버 목록에서 대상이 된 장 수. */
  server: number;
  included: readonly Included[];
  excluded: readonly Excluded[];
  /** 라이브 영상은 장 수와 따로 센다. `live.total = live.included + live.excluded`. */
  live: LiveVideos;
  parts: number;
}) {
  const pathOf = (folder: Folder) => folderPath(library, folder.id).map((each) => each.name);
  const videoOf = new Map(live.included.map((video) => [video.photoId, video]));
  const videoEntry = (video: IncludedVideo | undefined) =>
    video === undefined ? null : { path: video.path, sha256: video.sha256, bytes: video.bytes, part: video.part };
  return {
    format: "chaenpics-export",
    version: 1,
    exported_at: exportedAt.toISOString().replace(/\.\d{3}Z$/, "Z"),
    counts: {
      seen,
      added,
      server,
      included: included.length,
      excluded: excluded.length,
      live_videos: { total: live.total, included: live.included.length, excluded: live.excluded.length },
    },
    parts,
    photos: included.map(({ photo, path, part }) => ({
      id: photo.id,
      path,
      info_path: path + INFO_SUFFIX,
      sha256: photo.sha256,
      bytes: photo.bytes,
      part,
      live_video: videoEntry(videoOf.get(photo.id)),
    })),
    excluded: excluded.map(({ photoId, fileName, reason }) => ({
      id: photoId,
      file_name: fileName,
      reason,
      reason_text: EXCLUDED_TEXT[reason],
    })),
    excluded_live_videos: live.excluded.map(({ photoId, fileName, reason }) => ({
      id: photoId,
      file_name: fileName,
      reason,
      reason_text: EXCLUDED_VIDEO_TEXT[reason],
    })),
    folders: library.folders.map((folder) => ({ id: folder.id, parent_id: folder.parent_id, name: folder.name, path: pathOf(folder) })),
    day_memos: days.map((memo) => ({ id: memo.id, day: memo.target_id, body: memo.body, updated_at: memo.updated_at })),
    // 사진에 붙지 않은 태그와 그룹(topic, occasion, mood), 임시 태그 여부까지 남긴다.
    tags: lists.tags.map((tag) => ({ id: tag.id, kind: tag.kind, name: tag.name, status: tag.status })),
    // 인물 탭에서 숨긴 사람. 이름은 그 사람의 태그에서 읽는다.
    hidden: lists.hidden.map((entry) => ({
      kind: entry.kind,
      target_id: entry.target_id,
      name: library.tagById.get(entry.target_id)?.name ?? null,
    })),
  };
}

export const jsonBytes = (value: unknown) => new TextEncoder().encode(`${JSON.stringify(value, null, 2)}\n`);
