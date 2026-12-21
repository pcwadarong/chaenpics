import type { Folder } from "../api/types.ts";

export type FolderRow = { folder: Folder; depth: number };

/**
 * 폴더를 나무 순서(부모 바로 아래에 자식, 같은 자리에서는 `sort_order` 순)로 펴서 깊이와 함께 준다.
 * 부모를 모르는 폴더는 지우지 않고 화면에서만 뺀다(api/README.md "목록끼리 시점 맞추기"). 다음에 전체를 받으면 이어진다.
 */
export function flattenFolders(folders: readonly Folder[]): FolderRow[] {
  const children = Map.groupBy(folders, (folder) => folder.parent_id);
  const rows: FolderRow[] = [];
  const visit = (parentId: string | null, depth: number) => {
    for (const folder of (children.get(parentId) ?? []).toSorted((a, b) => a.sort_order - b.sort_order)) {
      rows.push({ folder, depth });
      visit(folder.id, depth + 1);
    }
  };
  visit(null, 0);
  return rows;
}
