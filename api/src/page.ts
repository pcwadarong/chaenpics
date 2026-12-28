import { ApiError } from "./errors.ts";

/**
 * 한 번에 주는 행의 수의 기본값. Worker 무료 플랜은 요청 하나에 CPU를 10ms까지 준다.
 * 사진 1,000장은 약 1MB이고 JSON을 풀고 다시 만드는 데 3ms쯤 걸린다(README "2만 장일 때").
 */
export const PAGE_SIZE = 1_000;

/**
 * 목록을 바꾸는 일이 생길 때마다 달라지는 값. 세 값 모두 줄어들지 않는다.
 * - `photo_changes`의 줄: 사진 수정, 휴지통, 복구, 메모(하루 메모도)와 링크의 추가, 수정, 삭제, 태그 붙이기와 떼기
 * - `undone_at`을 채운 줄: 되돌리기
 * - `purge_log`의 줄: 완전히 지우기
 * - `person_changes`의 줄과 `undone_at`을 채운 줄: 인물 탭의 이름 붙이기, 합치기, 이름 바꾸기, 숨기기, 임시 태그 남기기와 지우기, 정리 화면의 다시 추천 안 함과 그 해제, 폰이 찾은 얼굴 올리기, 비슷한 사진 묶음 쓰기(`similar.ts`), 그 되돌리기(`people.ts`)
 *
 * 지운 하루 메모의 글을 기록에서 없애는 것(`jobs/eraseDayMemos.ts`)도 넣지 않았다. 이미 목록에 없는 메모라 바뀌는 행이 없다.
 *
 * `memos`, `links`, `photo_tags`를 직접 세지 않는 이유는, 고치기만 하면 행의 수와 rowid가 그대로여서 바뀐 것이 드러나지 않기 때문이다.
 * 그래서 이 세 테이블은 `changes.ts`의 `changeAttached`로만 바꾼다.
 *
 * 새 사진, 새 폴더, 새 태그는 넣지 않았다. 맨 뒤에 붙을 뿐 이미 준 행을 바꾸지 않고, 업로드하는 동안에도 목록을 끝까지 읽을 수 있어야 한다.
 * 비우기 상태(`purge_requested_at`, `purge_run_id`, `purge_error`)도 넣지 않았다. 사진이 목록 사이를 옮겨 다니지 않아 빠지는 사진이 없는데,
 * 넣으면 잠긴 사진을 다시 시도할 때마다 전체를 처음부터 받게 된다. 대신 앱이 받아 둔 상태는 예전 것일 수 있다(README).
 * 끈 라이브의 영상을 지우는 것(`jobs/purgeTrash.ts`)도 넣지 않았다. 응답에서 `live_video_off_at`만 null로 바뀌고 사진은 목록 사이를 옮기지 않는다.
 * 앱은 다시 켤 때 409 `live_video_erased`로 알게 된다(README "목록끼리 시점 맞추기").
 * 폰이 잰 선명도(`POST /photos/blur`의 `blur_score`)도 넣지 않았다. 폰이 분석하는 내내 쓰는 값이라, 넣으면 그동안 목록을 끝까지 받지 못한다.
 * 이미 지나간 장의 점수가 예전 값일 수 있지만, 그 값을 잰 폰은 자기가 보낸 값을 알고 다음에 받을 때 맞춰진다.
 *
 * 사람과 반려동물의 이름, 임시 태그의 상태와 지우기는 `person_changes`로 드러난다. 폴더 이름 바꾸기는 `photo_changes`에 사진 없는 줄로 남아 드러난다.
 * 다른 태그의 이름을 바꾸거나 폴더를 지우는 라우트를 만들 때도 그 변경이 여기에 드러나게 해야 한다.
 */
const REVISION = `SELECT
  (SELECT ifnull(max(rowid), 0) FROM photo_changes) || '.' ||
  (SELECT count(*) FROM photo_changes WHERE undone_at IS NOT NULL) || '.' ||
  (SELECT ifnull(max(rowid), 0) FROM purge_log) || '.' ||
  (SELECT ifnull(max(rowid), 0) FROM person_changes) || '.' ||
  (SELECT count(*) FROM person_changes WHERE undone_at IS NOT NULL) AS revision`;

export type List = {
  /** 고정된 SQL만 넣는다. 요청에서 온 값은 `params`로 넘긴다. */
  from: string;
  /** 다른 목록의 cursor를 거절할 때 쓴다. 같은 테이블을 조건만 다르게 읽는 목록은 따로 정한다. 기본은 `from`이다. */
  name?: string;
  columns?: string;
  where?: string;
  /** `where`의 `?2`부터 들어간다. */
  params?: (string | number)[];
  /** 앞 장의 마지막 행(rowid가 `?1`) 다음을 고르는 조건과 순서. 기본은 만든 순서다. */
  after?: string;
  orderBy?: string;
  /** 한 행이 사진보다 훨씬 작은 목록만 늘린다. */
  pageSize?: number;
};

/** `revision`이 같은 응답끼리는 사진의 변경이 사이에 끼지 않았다. 앱이 여러 목록의 시점을 맞출 때 비교한다. */
export type Page<T> = { items: T[]; next_cursor: string | null; revision: string };

export const mapPage = <T, U>(page: Page<T>, toItem: (item: T) => U): Page<U> => ({ ...page, items: page.items.map(toItem) });

/**
 * 몇 번째부터가 아니라 마지막으로 준 행의 다음부터 준다. 앞의 행이 없어져도 나머지가 밀리지 않는다.
 * rowid로 이어 가는 이유는 새 행이 늘 맨 뒤에 붙기 때문이다. 무작위 id 순서면 새 사진이 이미 지나간 곳에 끼어 빠진다.
 *
 * 첫 장을 준 뒤에 사진이 바뀌었으면 이어서 주지 않고 409로 처음부터 다시 받게 한다.
 * 그냥 이어 주면 이미 지나간 곳의 사진이 복구됐을 때 그 사진이 조용히 빠진다.
 * 확인과 읽기를 한 트랜잭션에 둬서 그 사이에 바뀔 수 없다.
 */
export async function readPage<Row>(db: D1Database, cursor: string | undefined, list: List): Promise<Page<Row>> {
  const { from, columns = "*", name = from, where = "TRUE", params = [], pageSize = PAGE_SIZE } = list;
  const { after = "rowid > ?1", orderBy = "rowid" } = list;
  const parsed = cursor === undefined ? null : /^(\d+(?:\.\d+){4})-(\d{1,15})-(.+)$/.exec(cursor);
  if (cursor !== undefined && parsed?.[3] !== name) throw new ApiError(400, "invalid_cursor");

  // 첫 장과 나머지의 조건을 `OR`로 합치면 SQLite가 장마다 처음부터 다시 훑는다.
  const [state, page] = await db.batch<Record<string, unknown>>([
    db.prepare(REVISION),
    db
      .prepare(
        `SELECT rowid AS page_rowid, ${columns} FROM ${from}
         WHERE ${parsed === null ? "?1 IS NULL" : after} AND ${where} ORDER BY ${orderBy} LIMIT ${pageSize + 1}`,
      )
      .bind(parsed === null ? null : Number(parsed[2]), ...params),
  ]);
  const revision = state!.results[0]!.revision as string;
  if (parsed !== null && parsed[1] !== revision) throw new ApiError(409, "list_changed");

  const rows = page!.results.slice(0, pageSize);
  const hasMore = page!.results.length > pageSize;
  return {
    items: rows.map(({ page_rowid: _, ...row }) => row as Row),
    next_cursor: hasMore ? `${revision}-${rows.at(-1)!.page_rowid}-${name}` : null,
    revision,
  };
}
