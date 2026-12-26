/**
 * 올리기 전 확인. 어느 서버에 몇 장, 몇 GB, 새 폴더 몇 개인지 보여 주고, 올릴 장 수를 그대로 쳐야 시작한다(AGENTS.md 0-6).
 * prod면 그 전에 "prod"도 쳐야 한다(설계 4.6). 주소에 `staging`이 없으면 prod로 보므로 헷갈리면 더 조심하는 쪽이다.
 */
import type { Prompt } from "./prompt.ts";
import { KIND_LABEL, type Server } from "./server.ts";

const GB = 1024 ** 3;
export const sizeLabel = (bytes: number) => (bytes >= GB ? `${(bytes / GB).toFixed(1)}GB` : `${(bytes / 1024 ** 2).toFixed(1)}MB`);
export const countLabel = (n: number) => n.toLocaleString("ko-KR");

/** 친 장 수. 쉼표와 띄어쓰기는 빼고 본다. 숫자가 아니면 `null`. */
export function typedCount(text: string | null): number | null {
  const digits = (text ?? "").replace(/[,\s]/g, "");
  return /^\d+$/.test(digits) ? Number(digits) : null;
}

export type ToUpload = { photos: number; bytes: number; newFolders: number };

/** 확인을 받으면 `true`. 받지 못한 까닭은 `warn`으로 알린다. */
export async function confirmUpload(
  prompt: Prompt,
  server: Server,
  plan: ToUpload,
  log: (line: string) => void = console.log,
  warn: (line: string) => void = console.error,
): Promise<boolean> {
  log(`올릴 곳: ${KIND_LABEL[server.kind]}  ${server.base}`);
  log(`올릴 사진 ${countLabel(plan.photos)}장 · ${sizeLabel(plan.bytes)} · 새로 만들 폴더 ${countLabel(plan.newFolders)}개`);
  if (server.kind === "prod") {
    const typed = await prompt.visible("PROD 서버예요. 맞으면 prod를 쳐 주세요: ");
    if ((typed ?? "").trim().toLowerCase() !== "prod") {
      warn("prod를 치지 않아 올리지 않았어요");
      return false;
    }
  }
  const typed = typedCount(await prompt.visible(`시작하려면 올릴 장 수를 그대로 쳐 주세요 (${plan.photos}): `));
  if (typed !== plan.photos) {
    warn(`친 수가 올릴 장 수(${countLabel(plan.photos)})와 달라 올리지 않았어요`);
    return false;
  }
  return true;
}
