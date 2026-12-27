import { trackDialog } from "./history.ts";

/**
 * 좁은 창에서 폴더 목록을 여는 서랍. 넓은 창에서는 아무것도 하지 않는다.
 * `close(then)`의 `then`은 서랍이 다 닫히고 초점이 제자리로 간 뒤에 부른다. 바로 다른 창을 열 때 쓴다.
 */
export type Drawer = { open: () => void; close: (then?: () => void) => void; isOpen: () => boolean };

/** 서랍이 다루는 것. 화면 없이 시험하려고 만들지 않고 받는다(drawer.test.ts는 가짜를 넣는다). */
export type DrawerParts = {
  /** 열린 동안 사이드바를 담는 모달 창. 모달이라 바깥은 누를 수도, 초점이 갈 수도 없다. */
  dialog: HTMLDialogElement;
  sidebar: HTMLElement;
  /** 닫으면 사이드바를 돌려 놓을 곳. 넓은 창에서는 여기 맨 앞에 있다. */
  home: HTMLElement;
  /** 위 막대의 여는 단추. 닫히면 초점이 여기로 돌아온다. */
  opener: HTMLElement;
  /** 서랍을 쓰는 폭인지. app.css의 같은 폭과 맞춘다. */
  narrow: MediaQueryList;
  /** 화면을 다시 그리면 끊는다. 창 폭을 지켜보던 것을 놓아 지난 사이드바가 남지 않는다. */
  signal: AbortSignal;
  /** 지금 초점이 있는 요소. */
  focused?: () => Element | null;
};

/**
 * 사이드바를 모달 창에 옮겨 담아 연다. 따로 그린 목록을 두지 않아 넓은 창과 같은 나무, 같은 펼침 상태를 쓴다.
 * 닫는 길은 닫기, Esc(창의 cancel), 바깥 누르기, 폴더 고르기, 넓어진 창이고 모두 `close` 이벤트 하나로 모인다.
 */
export function drawer({ dialog, sidebar, home, opener, narrow, signal, focused = () => document.activeElement }: DrawerParts): Drawer {
  let widening = false;
  let after: (() => void)[] = [];
  const inSidebar = () => sidebar.querySelector<HTMLElement>('[aria-current="page"]') ?? sidebar.querySelector<HTMLElement>(".tab-title");

  dialog.addEventListener("close", () => {
    // close 이벤트는 나중에 온다. 그 사이에 고른 화면이 초점을 옮겼으면(검색칸 등) 빼앗지 않는다.
    const now = focused();
    const movedAway = now !== null && now !== now.ownerDocument?.body && now !== opener && !dialog.contains(now);
    home.prepend(sidebar);
    opener.setAttribute("aria-expanded", "false");
    // 넓어졌으면 여는 단추는 숨어 있어 초점을 받지 못한다. 사이드바의 같은 줄로 보낸다.
    if (widening) inSidebar()?.focus();
    else if (!movedAway) opener.focus();
    widening = false;
    const queued = after;
    after = [];
    for (const then of queued) then();
  });
  // 바깥(뒤판)을 누르면 창 자신이 받는다. 사이드바가 창을 꽉 채워 안을 누르면 사이드바 안의 요소가 받는다.
  dialog.addEventListener("click", (event) => {
    if (event.target === dialog) dialog.close();
  });
  narrow.addEventListener(
    "change",
    () => {
      if (narrow.matches || !dialog.open) return;
      widening = true;
      dialog.close();
    },
    { signal },
  );

  return {
    open() {
      if (!narrow.matches || dialog.open) return;
      dialog.append(sidebar);
      dialog.showModal();
      // 뒤로가기를 누르면 서랍만 닫힌다.
      trackDialog(dialog);
      opener.setAttribute("aria-expanded", "true");
      // 보던 폴더가 있으면 그 줄에, 없으면 맨 위 "folders"에 초점을 둔다.
      inSidebar()?.focus();
    },
    close(then) {
      if (!dialog.open) {
        then?.();
        return;
      }
      if (then !== undefined) after.push(then);
      dialog.close();
    },
    isOpen: () => dialog.open,
  };
}
