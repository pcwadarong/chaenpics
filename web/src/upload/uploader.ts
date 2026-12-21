/**
 * 한 파일을 올리는 순서. api/README.md "업로드"를 따른다.
 *
 * 열어 보기와 썸네일 → SHA-256·md5 → `POST /uploads` → 서명된 주소로 PUT(원본, 썸네일 둘) → `POST /photos`
 *
 * 여러 장은 한 장씩 차례로 올린다. 한 장이 실패해도 다음 장으로 넘어가고, 앞에서 올린 것은 되돌리지 않는다.
 * 서명된 주소는 이 함수 안에서만 쓰고 결과, 오류 문구, 로그에 담지 않는다.
 */
import { ApiError, type Client } from "../api/client.ts";
import type { Photo } from "../api/types.ts";
import type { FileHashes } from "./hash.ts";
import type { Prepared, ThumbName } from "./media.ts";
import { type Accepted, SNIFF_BYTES, sniff, uploadName } from "./sniff.ts";
import { EXIF_SCAN_BYTES, type TakenAt, takenAt } from "./takenAt.ts";

/** `POST /uploads`가 주는 서명된 요청. `headers`도 서명에 들어가서 그대로 보내야 한다. */
type SignedPut = { method: string; url: string; headers: Record<string, string> };
type UploadsResponse =
  | { status: "exists"; photo: Photo & { deleted_at: string | null } }
  | { status: "upload"; uploads: Record<"original" | ThumbName, SignedPut | null> };

export type Step = "checking" | "hashing" | "sending" | "recording";

export type Outcome =
  | { status: "uploaded"; photo: Photo }
  /** 이미 기록된 사진. `inTrash`면 휴지통에 있어 30일 뒤 지워진다. */
  | { status: "exists"; inTrash: boolean }
  | { status: "failed"; reason: string };

export type UploadDeps = {
  client: Pick<Client, "postJson">;
  /** R2로 직접 보내는 PUT. 개발 서버에서는 같은 출처의 `/cdn-cgi/local/r2/`로 간다. */
  put: (url: string, init: { method: string; headers: Record<string, string>; body: Blob }) => Promise<{ status: number }>;
  prepare: (file: Blob, kind: Accepted["kind"]) => Promise<Prepared>;
  hash: (file: Blob, onProgress: (readBytes: number) => void) => Promise<FileHashes>;
  takenAt?: (head: Uint8Array, lastModified: number) => TakenAt;
};

export type Progress = (step: Step, fraction?: number) => void;

export async function uploadFile(
  file: File,
  format: Accepted,
  folderId: string,
  deps: UploadDeps,
  progress: Progress = () => {},
): Promise<Outcome> {
  try {
    progress("checking");
    const prepared = await deps.prepare(file, format.kind);
    const head = new Uint8Array(await file.slice(0, EXIF_SCAN_BYTES).arrayBuffer());
    const when = (deps.takenAt ?? takenAt)(format.kind === "photo" ? head : new Uint8Array(), file.lastModified);

    progress("hashing", 0);
    const { sha256, md5 } = await deps.hash(file, (read) => progress("hashing", file.size === 0 ? 1 : read / file.size));
    const fileName = uploadName(file.name, format.extension);

    progress("sending");
    const answer = await deps.client.postJson<UploadsResponse>("/uploads", { sha256, file_name: fileName });
    if (answer.status === "exists") return { status: "exists", inTrash: answer.photo.deleted_at !== null };

    const bodies: Record<"original" | ThumbName, Blob> = { original: file, ...prepared.thumbs };
    for (const name of ["thumb_sm", "thumb_lg", "original"] as const) {
      const signed = answer.uploads[name];
      if (signed === null) continue;
      const { status } = await deps.put(signed.url, { method: signed.method, headers: signed.headers, body: bodies[name] });
      // 412는 같은 키가 이미 있다는 뜻이라 성공으로 본다(api/README.md "업로드" 4).
      if (!(status >= 200 && status < 300) && status !== 412) return { status: "failed", reason: putFailure(name, status) };
    }

    progress("recording");
    const photo = await deps.client.postJson<Photo & { deleted_at: string | null }>("/photos", {
      sha256,
      file_name: fileName,
      folder_id: folderId,
      mime: format.mime,
      bytes: file.size,
      md5,
      width: prepared.width,
      height: prepared.height,
      duration_ms: prepared.durationMs,
      kind: format.kind,
      favorite: false,
      film_stock: null,
      roll_no: null,
      ...when,
      taken_at_override: null,
      lat: null,
      lng: null,
      location_override: null,
      place_name: null,
      source: "photo_library",
      source_asset_id: null,
      exif_json: null,
    });
    // 기록하는 사이 같은 파일이 다른 기기에서 먼저 들어왔고 그게 휴지통에 있으면 여기로 온다.
    if (photo.deleted_at !== null) return { status: "exists", inTrash: true };
    return { status: "uploaded", photo };
  } catch (error) {
    return { status: "failed", reason: failureReason(error) };
  }
}

const PART_NAMES: Record<"original" | ThumbName, string> = { original: "원본", thumb_sm: "작은 썸네일", thumb_lg: "큰 썸네일" };

function putFailure(name: "original" | ThumbName, status: number) {
  if (status === 403) return `${PART_NAMES[name]}을 올릴 주소가 맞지 않았어요. 다시 놓아 주세요`;
  if (status === 400) return `${PART_NAMES[name]}이 올리는 동안 바뀌었어요. 다시 놓아 주세요`;
  return `${PART_NAMES[name]}을 올리지 못했어요 (${status})`;
}

/** 서버의 오류 코드를 사용자 문구로. 주소나 토큰은 담지 않는다. */
function failureReason(error: unknown): string {
  if (error instanceof ApiError) {
    switch (error.code) {
      case "photo_purging":
        return "휴지통에서 지우는 중인 사진이라 지금은 올릴 수 없어요";
      case "original_mismatch":
        return "서버에 있는 원본이 이 파일과 달라요. 앱에서 확인해 주세요";
      case "upload_incomplete":
        return "파일이 다 올라가지 않았어요. 다시 놓아 주세요";
      case "folder_not_found":
        return "받은 편지함을 찾지 못했어요";
      default:
        return `서버가 받지 않았어요 (${error.status} ${error.code})`;
    }
  }
  if (error instanceof Error && error.name === "UndecodableError") return `${error.message}. 폰에서 올려 주세요`;
  if (error instanceof TypeError) return "서버에 닿지 못했어요. 연결을 확인하고 다시 놓아 주세요";
  return "올리지 못했어요";
}

export type Sorted = { accepted: { file: File; format: Accepted }[]; rejected: { file: File; reason: string }[] };

/** 놓은 파일을 앞부분만 읽어 올릴 것과 거절할 것으로 나눈다. 장 수 확인(AGENTS.md 0-6)은 이 결과로 한다. */
export async function sortFiles(files: readonly File[]): Promise<Sorted> {
  const sorted: Sorted = { accepted: [], rejected: [] };
  for (const file of files) {
    let head: Uint8Array;
    try {
      head = new Uint8Array(await file.slice(0, SNIFF_BYTES).arrayBuffer());
    } catch {
      // 폴더를 놓으면 크기 0인 File로 오고 읽으면 실패한다.
      sorted.rejected.push({ file, reason: "읽을 수 없어요. 폴더라면 안의 파일을 골라 놓아 주세요" });
      continue;
    }
    const format = sniff(head, file.name);
    if (format.ok) sorted.accepted.push({ file, format });
    else sorted.rejected.push({ file, reason: format.reason });
  }
  return sorted;
}
