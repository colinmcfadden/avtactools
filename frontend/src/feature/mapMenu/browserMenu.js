import { useEffect } from "react";

// The map's right-click menu is the app's own, and the browser's must never open over it (the owner, 2026-12-07).
// Leaflet blocks the browser's menu only for a right-click that reaches the map's own listener, which leaves three
// ways through: a right-click on the app's menu itself (it opens with its corner under the pointer, so a second
// right-click lands on it), on something drawn over the map that keeps its events from the map (a doghouse, a
// helicopter's handles: Leaflet's disableClickPropagation stops `contextmenu` too), and anywhere off the map while
// the app's menu is open, which left it standing under the browser's. One listener on the document, in the capture
// phase so nothing can stop it first, covers all three.

/** The app's right-click menu (App.jsx). */
export const APP_MENU = ".ctx-menu";

// Where a right-click keeps the browser's menu even on the map: a field (paste), a link, and a popup's text (copy).
// The app's menu never opens on any of them.
const KEEPS_BROWSER_MENU = [
  "input",
  "textarea",
  "select",
  '[contenteditable]:not([contenteditable="false"])',
  "a[href]",
  ".leaflet-popup",
].join(", ");

/**
 * What a right-click on `target` does: whether the browser's own menu is blocked, and whether the app's menu, if
 * open, closes. On the map the map's own listener opens the app's menu again where the click landed.
 */
export function rightClickOn(target, mapElement) {
  const element = target instanceof Element ? target : (target?.parentElement ?? null);
  if (!element) return { blockBrowserMenu: false, closeAppMenu: true };
  const inAppMenu = !!element.closest(APP_MENU);
  const onMap = !!mapElement?.contains(element);
  const keeps = !!element.closest(KEEPS_BROWSER_MENU);
  return { blockBrowserMenu: (inAppMenu || onMap) && !keeps, closeAppMenu: !inAppMenu };
}

/** Keeps the browser's menu off the map and the app's menu, and closes the app's menu on a right-click elsewhere. */
export function useBrowserMenuGuard(mapElement, closeAppMenu) {
  useEffect(() => {
    const onContextMenu = (event) => {
      const { blockBrowserMenu, closeAppMenu: close } = rightClickOn(event.target, mapElement);
      if (blockBrowserMenu) event.preventDefault();
      if (close) closeAppMenu();
    };
    document.addEventListener("contextmenu", onContextMenu, true);
    return () => document.removeEventListener("contextmenu", onContextMenu, true);
  }, [mapElement, closeAppMenu]);
}
