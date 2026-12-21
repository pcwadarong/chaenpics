import { describe, expect, it } from "vitest";
import type { Folder } from "../api/types.ts";
import { flattenFolders } from "./folderTree.ts";

const folder = (id: string, parent_id: string | null, sort_order: number): Folder => ({
  id,
  parent_id,
  name: id,
  sort_order,
  cover_photo_id: null,
  offline_pinned: false,
  updated_at: "2026-12-01T00:00:00Z",
});

describe("flattenFolders", () => {
  it("받은 순서와 상관없이 부모 바로 아래에 자식을 sort_order 순으로 놓고 깊이를 붙여야 한다", () => {
    const rows = flattenFolders([
      folder("day2", "jeju", 1),
      folder("travel", null, 1),
      folder("jeju", "travel", 0),
      folder("inbox", null, 0),
      folder("day1", "jeju", 0),
    ]);

    expect(rows.map(({ folder, depth }) => `${depth}:${folder.id}`)).toEqual(["0:inbox", "0:travel", "1:jeju", "2:day1", "2:day2"]);
  });

  it("부모를 모르는 폴더가 있을 때 그 폴더와 하위 폴더는 화면에서 빼야 한다", () => {
    const rows = flattenFolders([folder("inbox", null, 0), folder("orphan", "missing", 0), folder("child", "orphan", 0)]);

    expect(rows.map(({ folder }) => folder.id)).toEqual(["inbox"]);
  });
});
