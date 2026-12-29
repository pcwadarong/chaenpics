import { Hono } from "hono";
import { z } from "zod";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { nowUtc, parseBody } from "../validate.ts";

/**
 * 한 번에 받는 짝의 수. 사본이 n장이면 짝은 n(n-1)/2개라 금방 늘어서, 폰은 이만큼씩 나눠 보낸다.
 * 짝 하나가 0.1KB 안쪽이라 1,000개면 0.1MB쯤이다(어림).
 */
export const MAX_PAIRS = 1_000;
/**
 * 한 번에 읽어 잇는 짝의 수. 넘으면 오래된 짝부터 이만큼만 잇고 `truncated`를 켠다.
 * 1만 6천 장에서 사본은 수백 쌍 안쪽으로 어림해 넉넉히 잡았다. 5,000개면 JSON이 0.5MB 안쪽이라 Worker의 CPU 10ms에 든다(어림).
 */
export const MAX_LISTED_PAIRS = 5_000;

/** 정리 화면의 "다시 추천 안 함"에 쓰는 짝의 이름. `photo_a`와 `photo_b`를 빈칸으로 잇는다(sync.ts의 `photo_changes` 토큰과 같은 모양). */
export const PAIR_ID = (a: string, b: string) => `${a} || ' ' || ${b}`;

const photoId = z.string().min(1);
const pairsBody = z.strictObject({
  method: z.int().min(1),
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
/** 주소의 `min_method`. 숫자 글자만 받는다(`z.coerce`는 빈 글자를 0으로 읽는다). */
const minMethod = z.string().regex(/^[1-9][0-9]{0,8}$/).transform(Number);

/** 보낸 짝의 사진 중 없는 것. */
const MISSING = `SELECT DISTINCT j.value FROM json_each(?1) p, json_each(p.value, '$.photo_ids') j
  WHERE j.value NOT IN (SELECT id FROM photos) ORDER BY j.value`;

/**
 * 짝을 더하거나 고친다. 같은 짝이 있으면 번호가 같거나 새로울 때만 바꾼다. 옛 번호로 찾은 결과가 늦게 와도 새 결과를 덮지 않는다.
 * 순서는 SQLite가 견준다(`min`, `max`). 표의 CHECK와 같은 견주기라 앱이 어느 순서로 보내도 맞는다.
 */
const UPSERT = `INSERT INTO copy_pairs (photo_a, photo_b, method, distance, found_at)
  SELECT min(a, b), max(a, b), ?2, distance, ?3 FROM (
    SELECT p.value ->> '$.photo_ids[0]' AS a, p.value ->> '$.photo_ids[1]' AS b, p.value ->> 'distance' AS distance FROM json_each(?1) p)
  WHERE a IN (SELECT id FROM photos) AND b IN (SELECT id FROM photos)
  ON CONFLICT (photo_a, photo_b) DO UPDATE SET method = excluded.method, distance = excluded.distance, found_at = excluded.found_at
  WHERE excluded.method >= copy_pairs.method`;

/**
 * 정리 탭에 보일 짝. 지운 사진(휴지통이나 완전히 지운 것)의 짝, 다시 추천 안 함으로 한 짝,
 * RAW와 JPEG처럼 같은 묶음 번호(`bundle_id`)인 짝, 이미 같은 비슷한 사진 묶음에 든 짝은 뺀다. 묶음은 자동이든 직접이든 풀었든 같다.
 * 그 묶음에서 이미 두 장을 함께 보여 주어서, 같은 두 장을 사본으로 또 보이지 않게 한다. 짝의 줄은 남아서 묶음이 없어지면 다시 보인다.
 */
const LISTED = `SELECT c.photo_a, c.photo_b, c.method, c.distance FROM copy_pairs c
  JOIN photos pa ON pa.id = c.photo_a
  JOIN photos pb ON pb.id = c.photo_b
  WHERE c.method >= ?1 AND pa.deleted_at IS NULL AND pb.deleted_at IS NULL
    AND (pa.bundle_id IS NULL OR pa.bundle_id IS NOT pb.bundle_id)
    AND NOT EXISTS (SELECT 1 FROM dismissed_suggestions d WHERE d.kind = 'copy_pair' AND d.target_id = ${PAIR_ID("c.photo_a", "c.photo_b")})
    AND NOT EXISTS (SELECT 1 FROM similar_members ma JOIN similar_members mb ON mb.group_id = ma.group_id
      WHERE ma.photo_id = c.photo_a AND mb.photo_id = c.photo_b)
  ORDER BY c.rowid LIMIT ${MAX_LISTED_PAIRS + 1}`;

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
    const { results } = await c.env.DB.prepare(LISTED).bind(parsed.data).all<Pair>();
    const truncated = results.length > MAX_LISTED_PAIRS;
    return c.json({ groups: connect(results.slice(0, MAX_LISTED_PAIRS)), truncated });
  });
