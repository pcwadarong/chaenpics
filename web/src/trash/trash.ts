/**
 * 웹에서 고른 사진을 휴지통으로 보내고, 방금 보낸 것을 되돌린다. 화면 없이 값과 요청만 다룬다(화면은 trashUi.ts).
 *
 * 웹은 휴지통 보내기만 한다(소유자 결정 2026-12-26). 휴지통 화면, 복구, 비우기는 앱에만 있다.
 * 서버의 `POST /photos/trash`는 `deleted_at`만 적고 R2의 파일은 건드리지 않는다. 원본을 지우는 길은 휴지통 비우기 하나뿐이다(AGENTS.md 0-2).
 */
import { ApiError, type Client } from "../api/client.ts";
import type { Photo } from "../api/types.ts";
import { photoCountText } from "../library/format.ts";
import type { Library } from "../library/library.ts";

/** 서버가 바꾼 뒤 돌려주는 사진. 목록과 달리 휴지통에 갔는지(`deleted_at`)가 있다. */
export type ChangedPhoto = Photo & { deleted_at: string | null };

type ChangeResponse = { change_id: string | null; changed_count: number; photos: ChangedPhoto[] };

/**
 * 사진 하나를 누르면 넣거나 빼는 사진들. 앱과 같게 화면에 보이는 칸의 사진만 보낸다(앱의 `PhotoSelection`은 보이는 칸 기준).
 * 앱의 그리드는 RAW와 JPEG 묶음을 한 칸으로 보여 그 칸의 두 장이 함께 가고, 웹은 짝을 두 칸으로 보여서
 * 두 칸이 모두 보일 때만 함께 고르고 함께 푼다. 메모 검색이나 태그로 거른 폴더에서 화면에 없는 짝은 보내지 않는다.
 */
export function membersOf(library: Library, visible: ReadonlySet<string>, photoId: string): string[] {
  const photo = library.photoById.get(photoId);
  if (photo === undefined || !visible.has(photoId)) return [];
  if (photo.bundle_id === null) return [photo.id];
  return (library.photosByBundle.get(photo.bundle_id) ?? [photo]).map(({ id }) => id).filter((id) => visible.has(id));
}

/** 누른 사진의 묶음이 모두 골라져 있으면 빼고, 아니면 넣는다. */
export function toggled(library: Library, visible: ReadonlySet<string>, selected: ReadonlySet<string>, photoId: string): Set<string> {
  const members = membersOf(library, visible, photoId);
  const next = new Set(selected);
  const isOn = members.length > 0 && members.every((id) => selected.has(id));
  for (const id of members) {
    if (isOn) next.delete(id);
    else next.add(id);
  }
  return next;
}

/** 휴지통에 보낼 사진 id. 그사이 목록에서 빠진 사진은 버린다. */
export const trashTargets = (library: Library, selected: ReadonlySet<string>) => [...selected].filter((id) => library.photoById.has(id));

export type ConfirmTexts = { title: string; detail: string; confirm: string };

/** 장 수 확인 시트의 글. 앱의 `BatchTarget`(휴지통)과 같다. 한 장이어도 확인받는다(docs/PLAN.md "고른 사진 삭제"). */
export function trashTexts(count: number): ConfirmTexts {
  return {
    title: "휴지통으로 보내기",
    detail: `고른 사진 ${photoCountText(count)}을 휴지통으로 보내요. 30일이 지나면 원본까지 완전히 지워져요`,
    confirm: `${photoCountText(count)} 휴지통으로 보내기`,
  };
}

/** 휴지통으로 보낸 결과. `changeId`가 없으면 바뀐 것이 없어 되돌릴 것도 없다. */
export type Trashed = { changeId: string | null; count: number; trashedIds: string[]; summary: string };

/** 서버가 거절했거나 답을 받지 못한 요청. `retry`면 같은 요청을 다시 보내도 되고, `reload`면 목록을 새로 읽어야 맞는다. */
export type Failure = { message: string; retry: boolean; reload: boolean };

export type Outcome<T> = { ok: true; value: T } | { ok: false; failure: Failure };

/**
 * 한 번 확인한 휴지통 보내기. `change_id`는 처음 한 번 만들고 다시 시도해도 그대로 쓴다.
 * 응답을 못 받았을 때 같은 id와 같은 내용으로 다시 보내야 서버가 두 번 바꾸지 않는다(api/README.md "응답을 못 받았을 때").
 * `confirmed_count`는 확인 시트에 보인 장 수다. 서버의 장 수와 다르면 아무것도 바꾸지 않는다.
 */
export function trashRequest(client: Client, photoIds: readonly string[], changeId: string = crypto.randomUUID()) {
  const body = { change_id: changeId, photo_ids: [...photoIds], confirmed_count: photoIds.length };
  return async (): Promise<Outcome<Trashed>> => {
    try {
      const response = await client.postJson<ChangeResponse>("/photos/trash", body);
      const trashedIds = response.photos.filter((photo) => photo.deleted_at !== null).map(({ id }) => id);
      const count = response.changed_count;
      return {
        ok: true,
        value: {
          changeId: response.change_id,
          count,
          trashedIds,
          summary: count === 0 ? "고른 사진이 모두 이미 휴지통에 있어요" : `사진 ${photoCountText(count)}을 휴지통으로 보냈어요`,
        },
      };
    } catch (error) {
      return { ok: false, failure: trashFailure(error) };
    }
  };
}

/** 휴지통 보내기가 실패했을 때의 글. 서버가 거절한 것은 아무것도 바꾸지 않은 것이다(api/README.md). */
export function trashFailure(error: unknown): Failure {
  const stopped = (message: string): Failure => ({ message, retry: false, reload: true });
  if (error instanceof ApiError) {
    if (error.code === "photo_not_found")
      return stopped("그사이 완전히 지워진 사진이 있어 아무것도 보내지 않았어요. 목록을 새로 읽어 주세요");
    if (error.code === "photo_purging")
      return stopped("완전히 지우는 중인 사진이 섞여 있어 아무것도 보내지 않았어요. 목록을 새로 읽어 주세요");
    if (error.code === "confirmation_required")
      return stopped("확인한 장 수와 서버의 장 수가 달라 아무것도 보내지 않았어요. 목록을 새로 읽어 주세요");
    // 같은 id로 다른 내용을 보냈다는 뜻이라 웹의 버그다. 무엇이 저장됐는지 목록부터 다시 본다.
    if (error.code === "change_id_reused") return stopped("보냈는지 확인하지 못했어요. 목록을 새로 읽어 주세요");
    if (error.status === 401) return { message: "로그인이 풀렸어요. 다시 로그인해 주세요", retry: false, reload: false };
    if (error.status === 403) return { message: "이 주소에서는 사진을 바꿀 수 없어요", retry: false, reload: false };
    // 그 밖의 거절(400 등)은 다시 보내도 같다. 다시 시도를 주지 않고 이유만 보인다.
    if (error.status < 500 && error.code !== "write_conflict" && error.code !== "unreadable_response") {
      return { message: `서버가 받지 않아 아무것도 보내지 않았어요 (${error.status} ${error.code})`, retry: false, reload: false };
    }
  }
  // 5xx, 답을 읽지 못함, 네트워크 오류. 저장됐는지 모른다. 같은 요청으로 다시 보내면 두 번 바뀌지 않는다.
  return { message: "휴지통에 갔는지 확인하지 못했어요. 다시 시도해 주세요", retry: true, reload: true };
}

export type UndoTexts = ConfirmTexts;

/** 되돌리기 시트의 글. 앱의 `BatchChange`(휴지통)와 같다. */
export function undoTexts(count: number): UndoTexts {
  const target = `사진 ${photoCountText(count)}을${count === 1 ? "" : " 모두"}`;
  return {
    title: "휴지통에서 꺼내기",
    detail: `${target} 원래 있던 폴더로 되돌려요`,
    confirm: count === 1 ? "되돌리기" : `${photoCountText(count)} 모두 되돌리기`,
  };
}

/** 되돌린 결과. `restored`는 휴지통에서 나온 사진의 지금 값이고, `reload`면 그 값을 몰라 목록을 다시 받아야 한다. */
export type Undone = { restored: Photo[]; reload: boolean };

/**
 * 방금 보낸 휴지통을 되돌린다. 복구(`/photos/restore`)가 아니라 그 변경의 기록으로 되돌려서(`POST /changes/:id/undo`, 앱과 같다)
 * 그 뒤에 다른 기기가 꺼냈거나 다시 버렸거나 완전히 지운 사진이 있으면 하나도 바꾸지 않는다.
 * 두 장 이상이면 장 수를 함께 보낸다. 다시 보내도 두 번 되돌려지지 않는다(`already_undone`).
 * `names`는 되돌리지 못하게 막은 사진을 알리는 데 쓴다. 휴지통으로 간 사진은 목록에 없어서 보내기 전에 받아 둔다.
 */
export function undoRequest(client: Client, trashed: Trashed, names: ReadonlyMap<string, string>) {
  const changeId = trashed.changeId;
  const body = trashed.count === 1 ? {} : { confirmed_count: trashed.count };
  return async (): Promise<Outcome<Undone>> => {
    if (changeId === null) return { ok: false, failure: { message: "되돌릴 것이 없어요", retry: false, reload: false } };
    try {
      const response = await client.postJson<ChangeResponse>(`/changes/${encodeURIComponent(changeId)}/undo`, body);
      return {
        ok: true,
        value: { restored: response.photos.filter((photo) => photo.deleted_at === null).map(withoutTrash), reload: false },
      };
    } catch (error) {
      if (error instanceof ApiError && error.code === "already_undone") return { ok: true, value: { restored: [], reload: true } };
      return { ok: false, failure: undoFailure(error, names) };
    }
  };
}

/** 목록의 사진 모양으로 돌린다. 목록에는 `deleted_at`이 없다. */
function withoutTrash({ deleted_at: _, ...photo }: ChangedPhoto): Photo {
  return photo;
}

/** 되돌리기가 실패했을 때의 글. 앱의 `UndoForm`과 같다. 웹에는 휴지통이 없어서 앱에서 복구하라고 덧붙인다. */
export function undoFailure(error: unknown, names: ReadonlyMap<string, string>): Failure {
  if (error instanceof ApiError) {
    if (error.code === "changed_later") {
      const ids = Array.isArray(error.body.photo_ids) ? (error.body.photo_ids as string[]) : [];
      const list = ids.map((id) => names.get(id) ?? "휴지통에 있는 사진").join("\n");
      return {
        message: `그 뒤에 휴지통에서 꺼냈거나, 다시 버렸거나, 완전히 지운 사진이 ${photoCountText(ids.length)} 있어 하나도 되돌리지 않았어요. 앱의 휴지통에서 복구해 주세요\n${list}`,
        retry: false,
        reload: true,
      };
    }
    if (error.code === "photo_purging") return { message: "완전히 지우는 중인 사진이 있어 되돌릴 수 없어요", retry: false, reload: true };
    if (error.status === 401) return { message: "로그인이 풀렸어요. 다시 로그인해 주세요", retry: false, reload: false };
    if (error.status === 403) return { message: "이 주소에서는 사진을 바꿀 수 없어요", retry: false, reload: false };
    // 그 밖의 거절은 다시 보내도 같다.
    if (error.status < 500 && error.code !== "write_conflict" && error.code !== "unreadable_response") {
      return { message: "되돌리지 못했어요. 앱의 휴지통에서 복구해 주세요", retry: false, reload: true };
    }
  }
  return { message: "되돌리지 못했어요. 다시 시도해 주세요", retry: true, reload: false };
}
