/**
 * 서로 상관없는 예약 작업을 차례로 돌린다. 하나가 실패해도 나머지는 돈다.
 * 실패마다 이름과 메시지를 로그에 남기고, 끝에 하나면 그 에러를, 둘 이상이면 모두 담은 `AggregateError`를 던져 실패한 실행으로 남긴다.
 * 에러 객체를 그대로 찍으면 붙어 있는 값(주소, 키)까지 로그에 남아서 메시지만 찍는다.
 */
export async function runSteps(steps: [name: string, run: () => Promise<void>][]): Promise<void> {
  const failures: unknown[] = [];
  for (const [name, run] of steps) {
    try {
      await run();
    } catch (error) {
      console.error(`${name} 실패: ${error instanceof Error ? error.message : "unknown"}`);
      failures.push(error);
    }
  }
  if (failures.length === 1) throw failures[0];
  if (failures.length > 1) throw new AggregateError(failures, `예약 작업 ${failures.length}개 실패`);
}
