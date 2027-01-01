// 새로 고칠 때 첫 그리기 전에 고른 테마를 건다. 그리기를 막는 head의 스크립트라 흰 화면이 번쩍이지 않는다.
// CSP가 인라인 스크립트를 막아 같은 출처의 파일로 둔다. 하는 일은 src/ui/theme.ts의 readTheme, applyTheme과 같다(theme.test.ts가 견준다).
(() => {
  let choice = "system";
  try {
    const value = localStorage.getItem("chaenpics-theme");
    if (value === "light" || value === "dark") choice = value;
  } catch {
    // 저장소를 못 쓰면 시스템이다.
  }
  if (choice !== "system") document.documentElement.setAttribute("data-theme", choice);
  // light-dark()를 모르는 브라우저는 색이 밝은 값뿐이라(tokens.css) 주소창 색도 밝은 쪽으로 둔다.
  const shown = typeof CSS !== "undefined" && CSS.supports("color", "light-dark(#000, #fff)") ? choice : "light";
  if (shown === "system") return;
  for (const meta of document.querySelectorAll('meta[name="theme-color"][data-scheme]')) {
    meta.setAttribute("media", meta.getAttribute("data-scheme") === shown ? "all" : "not all");
  }
})();
