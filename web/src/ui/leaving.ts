/**
 * 올리기와 내보내기가 도는 동안 페이지를 떠나지 않게 막는 곳을 한데 모은다.
 *
 * 로그아웃과 풀린 세션은 페이지를 다시 불러 처음부터 하는데, 브라우저의 "떠날까요?" 창에서 머무르기를 고르면
 * 앱은 그걸 알 길이 없다(이벤트가 없다). 그래서 앱이 떠날 때는 브라우저 창을 띄우지 않는다.
 * 로그아웃은 떠나기 전에 앱 안에서 묻고(`isBusy`), 풀린 세션은 남은 일이 어차피 401로 실패해 묻지 않는다.
 */
const busyChecks = new Set<() => boolean>();
let leavingOnPurpose = false;

// 시험(Node)에는 window가 없다.
if (typeof window !== "undefined") {
  window.addEventListener("beforeunload", (event) => {
    if (!leavingOnPurpose && isBusy()) event.preventDefault();
  });
}

/** 이 일이 도는 동안 탭을 닫거나 새로고침하면 브라우저가 묻는다. 돌려준 함수로 그만 지킨다. */
export function guardLeaving(isRunning: () => boolean): () => void {
  busyChecks.add(isRunning);
  return () => busyChecks.delete(isRunning);
}

/** 올리기나 내보내기가 돌고 있다. */
export const isBusy = () => [...busyChecks].some((check) => check());

/** 앱이 정한 떠남. 앱 안에서 이미 물었거나 물을 까닭이 없어서 브라우저 창 없이 다시 불러온다. */
export function reloadOnPurpose() {
  leavingOnPurpose = true;
  location.reload();
}
