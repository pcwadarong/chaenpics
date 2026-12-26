/**
 * 썸네일 작업 스레드 묶음. 스레드마다 한 번에 한 작업만 맡기고, 답은 그 스레드가 맡은 작업 번호와 같을 때만 받는다.
 * 그래서 한 작업의 썸네일이 다른 작업의 답으로 가는 길이 없다.
 *
 * - 멈춤: `timeoutMs`가 지나면 그 스레드를 죽이고 그 작업만 실패로 돌려준다. 다음 작업은 새 스레드가 맡는다.
 * - 죽음: 스레드가 오류로 끝나면 맡던 작업만 실패다.
 * - 번호가 다른 답: 무엇이 엇갈렸는지 모르니 그 스레드를 죽이고 맡던 작업도 실패로 둔다.
 * - 메모리: HEIC를 푸는 wasm 메모리는 줄어들지 않아서 `tasksPerWorker`개를 맡은 스레드는 새로 바꾼다.
 */
import { Worker } from "node:worker_threads";
import type { WorkerAnswer, WorkerReply, WorkerTask } from "./thumbRender.ts";

/** 시간 초과로 끝낸 작업의 이유. 부른 쪽(`thumbs.ts`)이 이 값으로 시간 초과를 센다. */
export const TIMED_OUT = "썸네일을 만들다 멈췄어요(시간 초과)";

export type PoolOptions = {
  size: number;
  timeoutMs: number;
  tasksPerWorker?: number;
  /** 시험에서 멈추거나 죽는 가짜 스레드를 쓸 때만 바꾼다. */
  workerUrl?: URL;
};

type Job = { id: number; task: WorkerTask; resolve: (answer: WorkerAnswer) => void };
/** `stopping`: 내리는 중이면 그 끝을 기다리는 약속. `retired`는 더 맡기지 않는다는 표시다. */
type Slot = { worker: Worker; job: Job | null; timer: NodeJS.Timeout | null; served: number; retired: boolean; stopping: Promise<void> | null };

const WORKER_URL = new URL("./thumbWorker.ts", import.meta.url);

export class ThumbPool {
  readonly #options: Required<Omit<PoolOptions, "workerUrl">> & { workerUrl: URL };
  /** 살아 있는 스레드. 안전 시험(api/test/safety.test.ts)이 지우기 낱말을 찾아서 Set 대신 배열로 둔다. */
  #slots: Slot[] = [];
  readonly #waiting: Job[] = [];
  #nextId = 1;
  #closed = false;

  constructor(options: PoolOptions) {
    this.#options = { tasksPerWorker: 100, workerUrl: WORKER_URL, ...options, size: Math.max(1, options.size) };
  }

  /** 작업 하나. 실패도 `ok: false`로 돌려주고 거절하지 않는다. */
  run(task: WorkerTask): Promise<WorkerAnswer> {
    if (this.#closed) return Promise.resolve({ ok: false, reason: "썸네일 만들기를 이미 끝냈어요" });
    return new Promise((resolve) => {
      this.#waiting.push({ id: this.#nextId++, task, resolve });
      this.#pump();
    });
  }

  /** 지금 살아 있는 스레드 번호. 시험이 `close` 뒤에 남은 것이 없는지 본다. */
  threadIds(): number[] {
    return this.#slots.map((slot) => slot.worker.threadId);
  }

  async close(): Promise<void> {
    this.#closed = true;
    for (const job of this.#waiting.splice(0)) job.resolve({ ok: false, reason: "썸네일 만들기를 멈췄어요" });
    await Promise.all([...this.#slots].map((slot) => this.#retire(slot, "썸네일 만들기를 멈췄어요")));
  }

  #pump(): void {
    while (this.#waiting.length > 0) {
      let slot = this.#slots.find((s) => s.job === null && !s.retired);
      if (slot === undefined) {
        if (this.#slots.length >= this.#options.size) return;
        slot = this.#spawn();
      }
      this.#assign(slot, this.#waiting.shift()!);
    }
  }

  #spawn(): Slot {
    const worker = new Worker(this.#options.workerUrl);
    const slot: Slot = { worker, job: null, timer: null, served: 0, retired: false, stopping: null };
    worker.on("message", (reply: WorkerReply) => this.#answered(slot, reply));
    worker.on("error", (error: unknown) => void this.#retire(slot, `썸네일을 만들다 멈췄어요: ${error instanceof Error ? error.message : String(error)}`));
    worker.on("exit", () => void this.#retire(slot, "썸네일을 만들던 스레드가 끝났어요"));
    this.#slots.push(slot);
    return slot;
  }

  #assign(slot: Slot, job: Job): void {
    slot.job = job;
    slot.served++;
    slot.timer = setTimeout(() => void this.#retire(slot, TIMED_OUT), this.#options.timeoutMs);
    slot.worker.postMessage({ id: job.id, task: job.task });
  }

  #answered(slot: Slot, reply: WorkerReply): void {
    const job = slot.job;
    if (slot.retired || job === null || reply?.id !== job.id) {
      void this.#retire(slot, "썸네일 답이 다른 작업 번호로 와서 버렸어요");
      return;
    }
    clearTimeout(slot.timer!);
    slot.job = null;
    slot.timer = null;
    job.resolve(reply.answer);
    if (slot.served >= this.#options.tasksPerWorker) void this.#retire(slot, "");
    this.#pump();
  }

  /**
   * 스레드를 내리고, 맡던 작업이 있으면 `reason`으로 실패를 돌려준다. 여러 번 불려도 한 번만 내리고, 다시 부른 쪽은
   * 처음 내리기가 끝날 때까지 기다린다. 그래야 `close`가 이미 내리는 중인 스레드까지 끝난 뒤에 돌아온다.
   */
  #retire(slot: Slot, reason: string): Promise<void> {
    if (slot.stopping !== null) return slot.stopping;
    slot.retired = true;
    if (slot.timer !== null) clearTimeout(slot.timer);
    const job = slot.job;
    slot.job = null;
    job?.resolve({ ok: false, reason });
    slot.stopping = (async () => {
      try {
        await slot.worker.terminate();
      } finally {
        this.#slots = this.#slots.filter((s) => s !== slot);
        if (!this.#closed) this.#pump();
      }
    })();
    return slot.stopping;
  }
}
