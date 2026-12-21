import { listPath } from "./client.ts";

/** `GET /folders`의 항목. 키는 api/README.md와 `library.json`의 것과 같다. */
export type Folder = {
  id: string;
  parent_id: string | null;
  name: string;
  sort_order: number;
  cover_photo_id: string | null;
  offline_pinned: boolean;
  updated_at: string;
};

export const FOLDERS = listPath<Folder>("/folders");
