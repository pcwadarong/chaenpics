import { Hono } from "hono";
import { z } from "zod";
import type { AppEnv } from "../env.ts";
import { nowUtc, parseBody } from "../validate.ts";

/** 보낼 값이 없다. 끝난 시각은 서버가 정한다(migrations/0011_backup_runs.sql). */
const finished = z.strictObject({});

/** 맥의 백업 스크립트(scripts/backup.sh)가 복사에 성공했을 때 부른다. 백업 알림이 마지막 기록을 본다(jobs/notify.ts). */
export const backups = new Hono<AppEnv>().post("/", async (c) => {
  await parseBody(c.req.raw, finished);
  const run = await c.env.DB.prepare("INSERT INTO backup_runs (id, finished_at) VALUES (?1, ?2) RETURNING *")
    .bind(crypto.randomUUID(), nowUtc())
    .first<{ id: string; finished_at: string }>();
  return c.json({ backup_run: run }, 201);
});
