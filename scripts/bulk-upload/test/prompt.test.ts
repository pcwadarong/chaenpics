/**
 * 보이지 않게 한 줄 받기(`src/prompt.ts`). 터미널은 raw 모드를 흉내 낸 스트림으로 본다.
 * 받은 값은 화면(출력)에 한 글자도 나가지 않아야 한다.
 */
import { PassThrough } from "node:stream";
import { describe, expect, it } from "vitest";
import { Cancelled, NotTerminal, openPrompt } from "../src/prompt.ts";

const SECRET = "c2VjcmV0LXByb21wdA.c2lnbmF0dXJl";

function fakeTerminal() {
  const input = Object.assign(new PassThrough(), { isTTY: true, modes: [] as boolean[] });
  (input as unknown as { setRawMode: (mode: boolean) => void }).setRawMode = (mode: boolean) => void input.modes.push(mode);
  const output = new PassThrough();
  let shown = "";
  output.on("data", (chunk) => (shown += chunk));
  return { input, output, shown: () => shown };
}

describe("터미널에서", () => {
  it("붙여 넣은 값을 되찍지 않고, 붙여 넣기 표시와 지운 글자를 뺀다", async () => {
    const { input, output, shown } = fakeTerminal();
    const prompt = openPrompt(input, output);
    const answer = prompt.hidden("값: ");
    input.write(`\u001b[200~${SECRET}x\u007f\u001b[201~`);
    input.write("\r");
    expect(await answer).toBe(SECRET);
    expect(shown()).toBe("값: \n");
    expect(input.modes).toEqual([true, false]);
  });

  it("Ctrl+V가 글자로 오면 오른쪽 클릭으로 붙여 넣으라고 한 번만 알린다", async () => {
    const { input, output, shown } = fakeTerminal();
    const answer = openPrompt(input, output).hidden("값: ");
    input.write("\u0016\u0016");
    input.write(`${SECRET}\n`);
    expect(await answer).toBe(SECRET);
    expect(shown().match(/오른쪽 클릭/g)).toHaveLength(1);
    expect(shown()).not.toContain(SECRET);
  });

  it("Ctrl+C면 그만두고 raw 모드를 되돌린다", async () => {
    const { input, output } = fakeTerminal();
    const answer = openPrompt(input, output).hidden("값: ");
    input.write(`${SECRET}\u0003`);
    await expect(answer).rejects.toBeInstanceOf(Cancelled);
    expect(input.modes).toEqual([true, false]);
  });

  it("붙여 넣기 표시가 두 덩어리로 나뉘어 와도 값에 남지 않는다", async () => {
    const { input, output } = fakeTerminal();
    const answer = openPrompt(input, output).hidden("값: ");
    input.write("\u001b[20");
    input.write(`0~${SECRET}\u001b`);
    input.write("[201~\r");
    expect(await answer).toBe(SECRET);
  });

  it("값 없이 온 Enter는 넘긴다. 앞에서 붙여 넣은 줄바꿈이 남아 다음 물음에 빈 값으로 들어가지 않게", async () => {
    const { input, output } = fakeTerminal();
    const prompt = openPrompt(input, output);
    const first = prompt.hidden("값: ");
    input.write("a\r\n");
    expect(await first).toBe("a");
    const second = prompt.hidden("값: ");
    input.write("\r");
    input.write("b\r");
    expect(await second).toBe("b");
  });

  it("여러 번 물을 수 있다", async () => {
    const { input, output } = fakeTerminal();
    const prompt = openPrompt(input, output);
    const first = prompt.hidden("값: ");
    input.write("a\r");
    expect(await first).toBe("a");
    const second = prompt.hidden("값: ");
    input.write("b\r");
    expect(await second).toBe("b");
  });
});

describe("터미널이 아니면", () => {
  it("시험용으로 켜지 않으면 받지 않는다(파이프로 넘긴 값은 PowerShell 기록에 남는다)", async () => {
    const input = new PassThrough();
    input.end(`${SECRET}\n`);
    await expect(openPrompt(input, new PassThrough()).hidden("값: ")).rejects.toBeInstanceOf(NotTerminal);
  });

  it("한 줄씩 읽고, 한꺼번에 온 줄은 다음 물음에 쓴다. 끝나면 null", async () => {
    const input = new PassThrough();
    const output = new PassThrough();
    let shown = "";
    output.on("data", (chunk) => (shown += chunk));
    const prompt = openPrompt(input, output, { allowPiped: true });
    input.end(`첫째\r\n${SECRET}\n`);
    expect(await prompt.hidden("값: ")).toBe("첫째");
    expect(await prompt.hidden("값: ")).toBe(SECRET);
    expect(await prompt.hidden("값: ")).toBeNull();
    expect(shown).not.toContain(SECRET);
  });
});
