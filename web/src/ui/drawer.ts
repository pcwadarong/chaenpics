/** 좁은 창에서 폴더 목록을 여는 서랍. 넓은 창에서는 아무것도 하지 않는다. */
export type Drawer = { open: () => void; close: () => void; isOpen: () => boolean };

/** 서랍이 다루는 것. 화면 없이 시험하려고 DOM 대신 필요한 모양만 받는다. */
export type DrawerParts = {
  /** 열린 동안 사이드바를 담는 모달 창. 모달이라 바깥은 누를 수도, 초점이 갈 수도 없다. */
  dialog: Pick<HTMLDialogElement, "open" | "showModal" | "close" | "append" | "addEventListener">;
  sidebar: Pick<HTMLElement, "querySelector">;
  /** 닫으면 사이드바를 돌려 놓을 곳. 넓은 창에서는 여기 맨 앞에 있다. */
  home: Pick<HTMLElement, "prepend">;
  /** 위 막대의 여는 단추. 닫히면 초점이 여기로 돌아온다. */
  opener: Pick<HTMLElement, "focus" | "setAttribute">;
  /** 서랍을 쓰는 폭인지. app.css의 같은 폭과 맞춘다. */
  narrow: Pick<MediaQueryList, "matches" | "addEventListener">;
};

/**
 * 사이드바를 모달 창에 옮겨 담아 연다. 따로 그린 목록을 두지 않아 넓은 창과 같은 나무, 같은 펼침 상태를 쓴다.
 * 닫는 길은 닫기, Esc(창의 cancel), 바깥 누르기, 폴더 고르기, 넓어진 창이고 모두 `close` 이벤트 하나로 모인다.
 */
export function drawer({ dialog, sidebar, home, opener, narrow }: DrawerParts): Drawer {
  dialog.addEventListener("close", () => {
    home.prepend(sidebar as Node);
    opener.setAttribute("aria-expanded", "false");
    opener.focus();
  });
  // 바깥(뒤판)을 누르면 창 자신이 받는다. 사이드바가 창을 꽉 채워 안을 누르면 사이드바 안의 요소가 받는다.
  dialog.addEventListener("click", (event) => {
    if (event.target === dialog) dialog.close();
  });
  narrow.addEventListener("change", () => {
    if (!narrow.matches && dialog.open) dialog.close();
  });

  return {
    open() {
      if (!narrow.matches || dialog.open) return;
      dialog.append(sidebar as Node);
      dialog.showModal();
      opener.setAttribute("aria-expanded", "true");
      // 보던 폴더가 있으면 그 줄에, 없으면 맨 위 "folders"에 초점을 둔다.
      const target = sidebar.querySelector<HTMLElement>('[aria-current="page"]') ?? sidebar.querySelector<HTMLElement>(".tab-title");
      target?.focus();
    },
    close() {
      if (dialog.open) dialog.close();
    },
    isOpen: () => dialog.open,
  };
}
