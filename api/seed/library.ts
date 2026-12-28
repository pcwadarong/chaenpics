import { readFileSync } from "node:fs";
import { join } from "node:path";

/** iOS 앱이 쓰는 목데이터 파일을 그대로 읽는다. 복사본을 두면 한쪽만 고쳤을 때 앱과 서버가 어긋난다. */
const LIBRARY_PATH = join(import.meta.dirname, "../../ios/Chaenpics/Resources/MockData/library.json");

type Row = Record<string, unknown>;

/** 최상위 키는 테이블 이름이고, 각 항목의 키는 컬럼 이름이다. */
export const library: Record<string, Row[]> = JSON.parse(readFileSync(LIBRARY_PATH, "utf8"));

/**
 * 컬럼을 따로 적지 않고 JSON의 키를 그대로 쓴다. 목데이터와 스키마가 어긋나면 시드가 에러로 멈춘다.
 * 이미 있는 행은 덮어쓰지 않아서 로컬에서 고친 값이 남는다.
 * `photoPatches`는 사진 id마다 목데이터 대신 넣을 값이다. 시드가 R2에 넣은 파일의 해시, 크기, 키를 준다.
 */
function seedStatements(photoPatches: Map<string, Row>): string[] {
  return [
    // 폴더의 대표 사진과 사진의 폴더가 서로를 가리켜서, 다 넣은 뒤에 외래 키를 검사한다.
    "PRAGMA defer_foreign_keys = on",
    ...Object.entries(library).flatMap(([table, rows]) =>
      rows.map((original) => {
        const row = table === "photos" ? { ...original, ...photoPatches.get(original.id as string) } : original;
        const columns = Object.keys(row).join(", ");
        const values = Object.values(row).map(toLiteral).join(", ");
        return `INSERT INTO ${table} (${columns}) VALUES (${values}) ON CONFLICT DO NOTHING`;
      }),
    ),
  ];
}

function toLiteral(value: unknown): string {
  if (value === null) return "NULL";
  if (typeof value === "boolean") return value ? "1" : "0";
  if (typeof value === "number") return String(value);
  const text = typeof value === "string" ? value : JSON.stringify(value);
  return `'${text.replaceAll("'", "''")}'`;
}

/** 이미 있는 값 때문에 시드를 넣을 수 없으면, DB의 오류 대신 무엇이 문제인지 알린다. 그때는 아무것도 넣지 않는다. */
export async function assertSeedable(db: D1Database): Promise<void> {
  const problems = [...(await findTakenFolderNames(db)), ...(await findPurgedPhotos(db))];
  if (problems.length > 0) {
    throw new Error(`${problems.join("\n")}\n처음 상태로 돌리려면 .wrangler/를 지우고 npm run db:setup을 다시 실행한다.`);
  }
}

export async function seedDatabase(db: D1Database, photoPatches: Map<string, Row> = new Map()): Promise<void> {
  await assertSeedable(db);
  await db.batch(seedStatements(photoPatches).map((sql) => db.prepare(sql)));
}

/** 같은 위치에 같은 이름의 폴더가 있으면 시드의 폴더는 건너뛰게 되고, 그 안의 폴더와 사진이 갈 곳을 잃는다. */
async function findTakenFolderNames(db: D1Database): Promise<string[]> {
  const { results } = await db
    .prepare(
      `SELECT f.id, f.name, s.value ->> 'id' AS seed_id, p.name AS parent_name
       FROM json_each(?) s
       JOIN folders f ON f.parent_id IS s.value ->> 'parent_id' AND f.name = s.value ->> 'name' AND f.deleted_at IS NULL
       LEFT JOIN folders p ON p.id = f.parent_id
       WHERE f.id <> s.value ->> 'id' AND s.value ->> 'id' NOT IN (SELECT id FROM folders)`,
    )
    .bind(JSON.stringify(library.folders))
    .all<{ id: string; name: string; seed_id: string; parent_name: string | null }>();
  return results.map(({ id, name, seed_id, parent_name }) => {
    const place = parent_name === null ? "맨 위" : `"${parent_name}" 폴더 안`;
    return `${place}에 "${name}" 폴더(${id})가 이미 있어 시드의 같은 이름 폴더(${seed_id})를 넣을 수 없다.`;
  });
}

/** 완전히 지운 사진을 다시 넣으면, 그 사진을 또 지울 때 `purge_log`에 같은 id가 있어 끝내지 못한다. */
async function findPurgedPhotos(db: D1Database): Promise<string[]> {
  const { results } = await db
    .prepare("SELECT photo_id FROM purge_log WHERE photo_id IN (SELECT value FROM json_each(?))")
    .bind(JSON.stringify(library.photos!.map(({ id }) => id)))
    .all<{ photo_id: string }>();
  if (results.length === 0) return [];
  return [`휴지통에서 완전히 지운 목데이터 사진은 다시 넣을 수 없다: ${results.map(({ photo_id }) => photo_id).join(", ")}`];
}
