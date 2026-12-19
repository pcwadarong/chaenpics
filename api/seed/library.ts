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
 */
export function seedStatements(): string[] {
  return [
    // 폴더의 대표 사진과 사진의 폴더가 서로를 가리켜서, 다 넣은 뒤에 외래 키를 검사한다.
    "PRAGMA defer_foreign_keys = on",
    ...Object.entries(library).flatMap(([table, rows]) =>
      rows.map((row) => {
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
