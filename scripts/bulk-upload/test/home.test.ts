import { describe, expect, it } from "vitest";
import { chooseHome } from "../src/home.ts";

const pick = (...paths: string[]) => chooseHome(paths.map((path) => ({ segments: path.split("/") }))).segments.join("/");

describe("chooseHome: 폴더 경로의 이름순 첫 폴더", () => {
  it("위쪽 폴더가 그 아래 폴더보다 먼저다. 파일 이름은 폴더를 가른 뒤에만 본다", () => {
    expect(pick("여행/Jeju/IMG_1 copy.jpg", "여행/img_1.jpg")).toBe("여행/img_1.jpg");
    expect(pick("여행/2024/IMG_2.jpg", "여행/IMG_2.jpg")).toBe("여행/IMG_2.jpg");
    expect(pick("간직/x.jpg", "IMG.jpg")).toBe("IMG.jpg");
  });

  it("다른 폴더끼리는 폴더 이름순이고, 같은 폴더 안에서만 파일 이름순이다", () => {
    expect(pick("여행/a.jpg", "간직/z.jpg")).toBe("간직/z.jpg");
    expect(pick("간직/b.jpg", "간직/a.jpg")).toBe("간직/a.jpg");
    expect(pick("간직/2024/a.jpg", "간직/2023/z.jpg")).toBe("간직/2023/z.jpg");
  });

  it("자모가 풀린 이름도 붙은 이름과 같은 자리로 본다", () => {
    expect(pick(`${"제주".normalize("NFD")}/b.jpg`, "제주/a.jpg")).toBe("제주/a.jpg");
  });
});
