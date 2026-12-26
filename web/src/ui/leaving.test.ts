import { describe, expect, it } from "vitest";
import { guardLeaving, isBusy } from "./leaving.ts";

describe("떠나기 막기", () => {
  it("지키는 일 가운데 하나라도 돌고 있으면 바쁘고, 그만 지키면 빠져야 한다", () => {
    let uploading = false;
    let exporting = false;
    const stopUpload = guardLeaving(() => uploading);
    const stopExport = guardLeaving(() => exporting);
    expect(isBusy()).toBe(false);
    exporting = true;
    expect(isBusy()).toBe(true);
    stopExport();
    expect(isBusy()).toBe(false);
    uploading = true;
    expect(isBusy()).toBe(true);
    stopUpload();
    expect(isBusy()).toBe(false);
  });
});
