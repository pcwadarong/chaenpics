/**
 * 썸네일 크기 규칙. 앱(`ThumbnailSize.fitted`), 웹(`media.ts`), 컴퓨터 올리기 스크립트(scripts/bulk-upload)가 같은 값을 쓴다.
 * 브라우저 API가 없는 파일이라 Node에서도 그대로 가져다 쓴다.
 * 긴 변 512px, 1600px(docs/PLAN.md "업로드 흐름"), JPEG(api가 `.jpg` 키로 받는다).
 */

export const THUMB_EDGES = { thumb_sm: 512, thumb_lg: 1600 } as const;
export type ThumbName = keyof typeof THUMB_EDGES;

/** 앱의 내보내기 JPEG(`ImageCopy.jpegQuality`)와 같은 값. */
export const JPEG_QUALITY = 0.85;

/** 긴 변을 `maxEdge`에 맞춘 크기. 원래 더 작으면 키우지 않는다. */
export function fitInside(width: number, height: number, maxEdge: number): { width: number; height: number } {
  const longest = Math.max(width, height);
  if (longest <= maxEdge) return { width, height };
  const scale = maxEdge / longest;
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
}
