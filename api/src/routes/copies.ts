import { Hono } from "hono";
import { z } from "zod";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { nowUtc, parseBody } from "../validate.ts";

/**
 * 한 번에 받는 짝의 수. 사본이 n장이면 짝은 n(n-1)/2개라 금방 늘어서, 폰은 이만큼씩 나눠 보낸다.
 * 사진 id가 UUID면 1,000개에 0.125MB다(맥의 node에서 잰 값).
 */
export const MAX_PAIRS = 1_000;
/**
 * 한 번에 읽어 잇는 짝의 수. 넘으면 오래된 짝부터 이만큼만 잇고 `truncated`를 켠다.
 * 1만 6천 장에서 사본은 수백 쌍 안쪽으로 어림해 넉넉히 잡았다. 5,000개를 다 채우면 JSON이 1.35~1.67MB이고(사진 id가 UUID,
 * 묶음이 작을수록 `photo_ids`가 늘어 크다), 맥의 node에서 묶고 JSON으로 만드는 데 4~8ms였다. 무료 플랜의 CPU 한도
 * 10ms에 빠듯하고, 배포한 Worker에서는 재지 못했다. 수백 쌍이면 이 10분의 1쯤이다.
 */
export const MAX_LISTED_PAIRS = 5_000;

/** 정리 화면의 "다시 추천 안 함"에 쓰는 짝의 이름. `photo_a`와 `photo_b`를 빈칸으로 잇는다(sync.ts의 `photo_changes` 토큰과 같은 모양). */
export const PAIR_ID = (a: string, b: string) => `${a} || ' ' || ${b}`;

/** 찾는 방법의 번호의 끝. 올리기(`method`)와 읽기(`min_method`)가 같은 범위를 받아, 올린 번호로 늘 읽을 수 있다. 주소의 글자 수(9자리)에 맞췄다. */
export const MAX_METHOD = 999_999_999;

const photoId = z.string().min(1);
const pairsBody = z.strictObject({
  method: z.int().min(1).max(MAX_METHOD),
  pairs: z
    .array(
      z.strictObject({
        photo_ids: z.tuple([photoId, photoId]).refine(([a, b]) => a !== b, "같은 사진끼리는 짝이 아니다"),
        distance: z.number().min(0),
      }),
    )
    .min(1)
    .max(MAX_PAIRS)
    .refine((pairs) => {
      const keys = pairs.map(({ photo_ids }) => [...photo_ids].sort().join(" "));
      return new Set(keys).size === keys.length;
    }, "같은 짝이 두 번 들어 있다"),
});
/** 주소의 `min_method`. 숫자 글자만 받는다(`z.coerce`는 빈 글자를 0으로 읽는다). 9자리까지라 `MAX_METHOD`까지다. */
const minMethod = z.string().regex(/^[1-9][0-9]{0,8}$/).transform(Number);

/** 보낸 짝의 사진 중 없는 것. */
const MISSING = `SELECT DISTINCT j.value FROM json_each(?1) p, json_each(p.value, '$.photo_ids') j
  WHERE j.value NOT IN (SELECT id FROM photos) ORDER BY j.value`;

/**
 * 짝을 더하거나 고친다. 같은 짝이 있으면 번호가 새롭거나, 같은 번호에 거리가 다를 때만 바꾼다. 옛 번호로 찾은 결과가 늦게 와도 새 결과를 덮지 않는다.
 * 번호와 거리가 같으면 쓰지 않는다. 다시 보낸 짝이 D1 하루 쓰기 한도(쓴 행)를 쓰지 않게 한다. `found_at`은 처음 찾은 때로 남는다.
 * 순서는 SQLite가 견준다(`min`, `max`). 표의 CHECK와 같은 견주기라 앱이 어느 순서로 보내도 맞는다.
 */
const UPSERT = `INSERT INTO copy_pairs (photo_a, photo_b, method, distance, found_at)
  SELECT min(a, b), max(a, b), ?2, distance, ?3 FROM (
    SELECT p.value ->> '$.photo_ids[0]' AS a, p.value ->> '$.photo_ids[1]' AS b, p.value ->> 'distance' AS distance FROM json_each(?1) p)
  WHERE a IN (SELECT id FROM photos) AND b IN (SELECT id FROM photos)
  ON CONFLICT (photo_a, photo_b) DO UPDATE SET method = excluded.method, distance = excluded.distance, found_at = excluded.found_at
  WHERE excluded.method > copy_pairs.method OR (excluded.method = copy_pairs.method AND excluded.distance IS NOT copy_pairs.distance)`;

/**
 * 정리 탭에 보일 짝. 지운 사진(휴지통이나 완전히 지운 것)의 짝, 다시 추천 안 함으로 한 짝,
 * RAW와 JPEG처럼 같은 묶음 번호(`bundle_id`)인 짝, 이미 같은 비슷한 사진 묶음에 든 짝은 뺀다. 묶음은 자동이든 직접이든 풀었든 같다.
 * 그 묶음에서 이미 두 장을 함께 보여 주어서, 같은 두 장을 사본으로 또 보이지 않게 한다. 짝의 줄은 남아서 묶음이 없어지면 다시 보인다.
 * `?1`이 `min_method`다.
 */
const VISIBLE = `FROM copy_pairs c
  JOIN photos pa ON pa.id = c.photo_a
  JOIN photos pb ON pb.id = c.photo_b
  WHERE c.method >= ?1 AND pa.deleted_at IS NULL AND pb.deleted_at IS NULL
    AND (pa.bundle_id IS NULL OR pa.bundle_id IS NOT pb.bundle_id)
    AND NOT EXISTS (SELECT 1 FROM dismissed_suggestions d WHERE d.kind = 'copy_pair' AND d.target_id = ${PAIR_ID("c.photo_a", "c.photo_b")})
    AND NOT EXISTS (SELECT 1 FROM similar_members ma JOIN similar_members mb ON mb.group_id = ma.group_id
      WHERE ma.photo_id = c.photo_a AND mb.photo_id = c.photo_b)`;

const LISTED = `SELECT c.rowid AS seq, c.photo_a, c.photo_b, c.method, c.distance ${VISIBLE} ORDER BY c.rowid LIMIT ${MAX_LISTED_PAIRS + 1}`;

/**
 * 잘린 뒤의 짝(`?2`보다 늦은 줄)에 든 사진 중 `?3`(잇은 사진)에 있는 것. 이 사진의 묶음은 잘린 뒤로 더 이어져서 반쪽이다.
 * 짝의 두 칸에 각각 색인이 있어(기본 키, `copy_pairs_photo_b`) 사진마다 두 번 찾는다. 잇은 사진은 많아야 1만 장이다.
 */
const CUT = `SELECT j.value FROM json_each(?3) j
  WHERE EXISTS (SELECT 1 ${VISIBLE} AND c.rowid > ?2 AND c.photo_a = j.value)
    OR EXISTS (SELECT 1 ${VISIBLE} AND c.rowid > ?2 AND c.photo_b = j.value)`;

type Pair = { photo_a: string; photo_b: string; method: number; distance: number };

/**
 * 짝으로 이어진 사진을 한 묶음으로 모은다. A와 B, B와 C가 짝이면 A와 C가 짝이 아니어도 셋이 한 묶음이다.
 * 사본의 사본은 크기를 두 번 바꿔 A와 C의 거리가 기준을 넘을 수 있다. 짝만 보이면 같은 사진이 두 묶음에 나뉘어 나오고,
 * 한쪽에서 지운 사진이 다른 쪽에서 남아 헷갈린다. 묶음마다 `pairs`를 함께 주어, 앱이 어느 두 장이 직접 닮았는지 보일 수 있다.
 */
function connect(pairs: Pair[]) {
  const parent = new Map<string, string>();
  const root = (id: string): string => {
    let at = id;
    // 한 칸씩 건너뛰며 길을 줄인다. 짝이 5,000개여도 사슬이 길어지지 않는다.
    while (parent.get(at) !== at) {
      const up = parent.get(parent.get(at)!)!;
      parent.set(at, up);
      at = up;
    }
    return at;
  };
  for (const { photo_a, photo_b } of pairs) {
    for (const id of [photo_a, photo_b]) if (!parent.has(id)) parent.set(id, id);
    const [a, b] = [root(photo_a), root(photo_b)];
    if (a !== b) parent.set(a < b ? b : a, a < b ? a : b);
  }
  const groups = new Map<string, { photo_ids: string[]; pairs: (Pair & { target_id: string })[] }>();
  for (const pair of pairs) {
    const key = root(pair.photo_a);
    const group = groups.get(key) ?? { photo_ids: [], pairs: [] };
    groups.set(key, group);
    group.pairs.push({ ...pair, target_id: `${pair.photo_a} ${pair.photo_b}` });
  }
  for (const group of groups.values()) {
    group.photo_ids = [...new Set(group.pairs.flatMap(({ photo_a, photo_b }) => [photo_a, photo_b]))].sort();
    group.pairs.sort((x, y) => (x.target_id < y.target_id ? -1 : 1));
  }
  return [...groups.values()].sort((x, y) => (x.photo_ids[0]! < y.photo_ids[0]! ? -1 : 1));
}

/**
 * 찍은 날이 달라진 똑같은 사진(0019_copy_pairs.sql). 정리 탭에서만 쓰고 그리드에는 보이지 않는다. 옛 앱과 웹은 이 주소를 모른다.
 * 지우기는 이 표가 하지 않는다. 소유자가 정리 탭에서 고른 사진만 휴지통 보내기(장 수 확인)로 간다.
 */
export const copies = new Hono<AppEnv>()
  /**
   * 폰이 찾은 짝을 올린다. 날짜와 상관없이 떨어진 두 장을 짝으로 받고, 이미 있는 짝은 그대로 두고 더하기만 한다.
   * 그래서 나눠 보내거나 다시 보내도 결과가 같다. 없는 사진(완전히 지운 사진)이 든 짝은 건너뛰고 `skipped_photo_ids`로 알린다.
   * 휴지통에 있는 사진의 짝은 받아 두고 읽을 때 뺀다. 복구하면 다시 보인다.
   * 폰이 계산한 값이고 사진의 값을 바꾸지 않아 장 수를 확인받지 않는다. 다시 계산할 수 있어 변경 기록도 남기지 않고 `revision`도 그대로다(`POST /photos/blur`와 같다).
   */
  .post("/copy-pairs", async (c) => {
    const db = c.env.DB;
    const { method, pairs } = await parseBody(c.req.raw, pairsBody);
    const sent = JSON.stringify(pairs);
    const [missing, written] = await db.batch<{ value: string }>([
      db.prepare(MISSING).bind(sent),
      db.prepare(UPSERT).bind(sent, method, nowUtc()),
    ]);
    return c.json({ written: written!.meta.changes, skipped_photo_ids: missing!.results.map(({ value }) => value) });
  })
  /**
   * 정리 탭에 보일 사본 묶음. `min_method`보다 옛 번호에만 남은 짝은 읽지 않는다.
   * 앱은 찾는 방법을 바꾸면 새 번호로 모두 다시 올린 뒤 `min_method`를 올린다. 그때까지는 옛 번호를 읽어 묶음이 반쯤 비지 않는다.
   * 다시 추천 안 함은 번호와 상관없이 남는다. 같은 두 장이면 이름(`target_id`)이 같기 때문이다.
   * 나눠 주지 않고 한 번에 준다. 묶음이 여러 장을 건너 이어져서 나눠 읽으면 한 묶음이 두 장에 갈린다.
   */
  .get("/copy-groups", async (c) => {
    const parsed = minMethod.safeParse(c.req.query("min_method"));
    if (!parsed.success) throw new ApiError(400, "invalid_query", { min_method: c.req.query("min_method") ?? null });
    const db = c.env.DB;
    const { results } = await db.prepare(LISTED).bind(parsed.data).all<Pair & { seq: number }>();
    const truncated = results.length > MAX_LISTED_PAIRS;
    const kept = results.slice(0, MAX_LISTED_PAIRS);
    const groups = connect(kept.map(({ seq: _, ...pair }) => pair));
    if (!truncated) return c.json({ groups, truncated });
    // 잘린 뒤로 더 이어지는 묶음은 뺀다. 반쪽만 보이면 같은 사진이 다음에 읽을 때 다른 묶음으로 나뉘어 나온다.
    const ids = groups.flatMap(({ photo_ids }) => photo_ids);
    const cut = await db.prepare(CUT).bind(parsed.data, kept.at(-1)!.seq, JSON.stringify(ids)).all<{ value: string }>();
    const reached = new Set(cut.results.map(({ value }) => value));
    return c.json({ groups: groups.filter(({ photo_ids }) => !photo_ids.some((id) => reached.has(id))), truncated });
  });
