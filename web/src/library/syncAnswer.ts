/**
 * `GET /sync`의 답을 읽고 받아 둔 목록에 넣는다. 넣는 규칙은 api/README.md "바뀐 것만 받기"와 docs/CACHING.md 5-2절 그대로다.
 * 웹은 얼굴과 비슷한 사진 묶음을 쓰지 않아 `faces`, `similar`는 읽지 않는다.
 */
import type { Folder, HiddenEntry, Memo, Photo, PhotoLink, PhotoTag, Tag } from "../api/types.ts";
import type { LibraryLists } from "./library.ts";

/** 서버의 `/sync` 사진은 목록과 같은 모양에 휴지통에 갔는지(`deleted_at`)가 있다. */
type SyncPhoto = Photo & { deleted_at: string | null };

export type SyncChanges = {
  token: string;
  photos: SyncPhoto[];
  removed_photo_ids: string[];
  days: string[];
  photo_tags: PhotoTag[];
  memos: Memo[];
  links: PhotoLink[];
  tags: Tag[] | null;
  folders: Folder[] | null;
  dismissed_suggestions: HiddenEntry[] | null;
};

/** 토큰으로 이어 받을 수 없다는 답. 같이 온 토큰을 들고 전체를 받는다. */
export type FullRequired = { full_required: string; token: string };

export type SyncAnswer = SyncChanges | FullRequired;

/** 답의 모양이 틀렸다. 받아 둔 목록에 넣지 않고 전체를 받는다. */
export class SyncAnswerError extends Error {
  constructor(what: string) {
    super(`/sync 답을 읽지 못했어요: ${what}`);
    this.name = "SyncAnswerError";
  }
}

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null;

/**
 * 답이 넣을 수 있는 모양인지 본다. 칸마다 목록인지와 id 같은 열쇠 값만 보고, 사진의 나머지 칸은 서버의 목록 라우트와 같다고 믿는다.
 * 모양이 틀린 답을 그대로 넣으면 받아 둔 목록이 조용히 깨지고 다음 `/sync`부터는 맞출 길이 없다.
 */
export function readSyncAnswer(body: unknown): SyncAnswer {
  if (!isObject(body) || typeof body.token !== "string" || body.token === "") throw new SyncAnswerError("token");
  if (typeof body.full_required === "string") return { full_required: body.full_required, token: body.token };
  const list = (key: string, check: (item: Record<string, unknown>) => boolean) => {
    const value = body[key];
    if (!Array.isArray(value) || !value.every((item) => isObject(item) && check(item))) throw new SyncAnswerError(key);
    return value;
  };
  const whole = (key: string, check: (item: Record<string, unknown>) => boolean) => (body[key] === null ? null : list(key, check));
  const hasId = (item: Record<string, unknown>) => typeof item.id === "string";
  const strings = (key: string) => {
    const value = body[key];
    if (!Array.isArray(value) || !value.every((item) => typeof item === "string")) throw new SyncAnswerError(key);
    return value as string[];
  };
  return {
    token: body.token,
    photos: list(
      "photos",
      (photo) => hasId(photo) && typeof photo.folder_id === "string" && typeof photo.sha256 === "string",
    ) as SyncPhoto[],
    removed_photo_ids: strings("removed_photo_ids"),
    days: strings("days"),
    photo_tags: list("photo_tags", (row) => typeof row.photo_id === "string" && typeof row.tag_id === "string") as PhotoTag[],
    memos: list("memos", (memo) => hasId(memo) && typeof memo.target_kind === "string" && typeof memo.target_id === "string") as Memo[],
    links: list("links", (link) => hasId(link) && typeof link.photo_id === "string") as PhotoLink[],
    tags: whole("tags", hasId) as Tag[] | null,
    folders: whole("folders", hasId) as Folder[] | null,
    dismissed_suggestions: whole("dismissed_suggestions", (row) => typeof row.kind === "string" && typeof row.target_id === "string") as
      | HiddenEntry[]
      | null,
  };
}

/** `GET /people/hidden`이 주는 종류. `/sync`의 `dismissed_suggestions`는 `GET /cleanup/dismissed`의 것도 합쳐 준다. */
const HIDDEN_KINDS = new Set(["hidden_person", "hidden_face"]);

/** 바뀐 것이 하나도 없는 답이면 거짓. 토큰만 새로 둔다. */
export const hasChanges = (changes: SyncChanges) =>
  changes.photos.length > 0 ||
  changes.removed_photo_ids.length > 0 ||
  changes.days.length > 0 ||
  changes.tags !== null ||
  changes.folders !== null ||
  changes.dismissed_suggestions !== null;

/**
 * 받아 둔 목록에 바뀐 것을 넣은 새 목록. 받은 목록은 고치지 않는다.
 * - 사진은 id마다 바꿔 끼운다. 웹의 목록은 `GET /photos`(휴지통 밖)라서 `deleted_at`이 있는 사진과 완전히 지운 사진은 뺀다.
 * - 사진의 태그, 메모, 링크는 답에 든 사진(휴지통의 것까지)과 하루에 딸린 것을 모두 지우고 답의 것으로 바꾼다. `GET /photo-tags`,
 *   `/memos`, `/links`는 휴지통 사진의 것도 주므로 휴지통 사진의 것도 남긴다.
 * - 태그, 폴더, 숨김은 null이 아니면 통째로 바꾼다.
 */
export function applyChanges(lists: LibraryLists, changes: SyncChanges): LibraryLists {
  const touched = new Set([...changes.photos.map(({ id }) => id), ...changes.removed_photo_ids]);
  const days = new Set(changes.days);
  const listed = new Map(lists.photos.map((photo) => [photo.id, photo]));
  for (const id of changes.removed_photo_ids) listed.delete(id);
  for (const { deleted_at, ...photo } of changes.photos) {
    if (deleted_at === null) listed.set(photo.id, photo);
    else listed.delete(photo.id);
  }
  const ownMemo = (memo: Memo) => (memo.target_kind === "day" ? days.has(memo.target_id) : touched.has(memo.target_id));
  return {
    folders: changes.folders ?? lists.folders,
    photos: [...listed.values()],
    tags: changes.tags ?? lists.tags,
    photoTags: [...lists.photoTags.filter((row) => !touched.has(row.photo_id)), ...changes.photo_tags],
    memos: [...lists.memos.filter((memo) => !ownMemo(memo)), ...changes.memos],
    links: [...lists.links.filter((link) => !touched.has(link.photo_id)), ...changes.links],
    hidden:
      changes.dismissed_suggestions === null
        ? lists.hidden
        : changes.dismissed_suggestions.filter((row) => HIDDEN_KINDS.has(row.kind)).map(({ kind, target_id }) => ({ kind, target_id })),
  };
}
