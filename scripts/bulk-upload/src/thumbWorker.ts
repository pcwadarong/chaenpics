/**
 * 썸네일 작업 스레드의 입구. 한 번에 한 작업을 받아 `makeThumbs`로 그리고, 받은 작업 번호를 그대로 붙여 답한다.
 */
import { parentPort } from "node:worker_threads";
import { makeThumbs, type WorkerReply, type WorkerRequest } from "./thumbRender.ts";

parentPort!.on("message", async ({ id, task }: WorkerRequest) => {
  const reply: WorkerReply = { id, answer: await makeThumbs(task) };
  // 썸네일은 몇백 KB라 옮기지 않고 복사해 보낸다. sharp가 만든 버퍼는 옮길 수 없을 때가 있다.
  parentPort!.postMessage(reply);
});
