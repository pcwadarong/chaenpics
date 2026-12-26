/**
 * 썸네일 스레드 대신 쓰는 시험용 스레드. 파일 이름에 따라 멈추고, 죽고, 다른 번호로 답한다.
 * 그 밖의 파일은 진짜 `makeThumbs`로 그리되 답을 늦게 보내 순서를 섞는다.
 */
import { parentPort } from "node:worker_threads";
import { makeThumbs, type WorkerRequest } from "../../src/thumbRender.ts";

parentPort!.on("message", async ({ id, task }: WorkerRequest) => {
  const name = task.source.kind === "bytes" ? "" : task.source.path;
  if (name.includes("stall")) return;
  if (name.includes("crash")) process.exit(3);
  if (name.includes("throw")) throw new Error("일부러 낸 오류");
  const answer = await makeThumbs(task);
  await new Promise((resolve) => setTimeout(resolve, Math.floor(Math.random() * 40)));
  parentPort!.postMessage({ id: name.includes("wrong") ? id + 1000 : id, answer });
});
