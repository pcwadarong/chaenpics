import { globSync, readFileSync } from "node:fs";
import { expect, it } from "vitest";

it("서버 코드를 훑었을 때, R2 파일을 지우는 호출이 없어야 한다", () => {
  const files = globSync("{src,seed}/**/*.ts", { cwd: `${import.meta.dirname}/..` });
  const deleting = files.filter((file) =>
    /\bdelete\s*\(|["'`]delete["'`]|DeleteObject/i.test(readFileSync(`${import.meta.dirname}/../${file}`, "utf8")),
  );

  expect(files).toContain("src/storage.ts");
  expect(deleting).toEqual([]);
});
