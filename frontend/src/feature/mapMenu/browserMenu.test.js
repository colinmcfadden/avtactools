import { renderHook } from "@testing-library/react";
import { rightClickOn, useBrowserMenuGuard } from "./browserMenu";

// The page as the guard meets it: the map with a tile, a doghouse that keeps its events from the map (Leaflet's
// disableClickPropagation), a doghouse field being typed in, a popup, an attribution link; the app's menu; a panel.
function page() {
  document.body.innerHTML = `
    <div class="leaflet-container" id="map">
      <img class="leaflet-tile" id="tile" />
      <div class="doghouse"><span class="dh-input" id="label">RP1</span>
        <span class="dh-input" id="typing" contenteditable="true">105</span></div>
      <div class="leaflet-popup"><p id="popup">LP 4 · 16S GC 12345 67890</p></div>
      <div class="leaflet-control-attribution"><a href="https://www.mapbox.com/about/maps/" id="credit">© Mapbox</a></div>
    </div>
    <div class="ctx-menu" id="menu"><button id="item">Set as Target</button></div>
    <div class="panel"><button id="panel">Routes</button><input id="field" /></div>`;
  const stopsAtItself = document.getElementById("label");
  stopsAtItself.addEventListener("contextmenu", (event) => event.stopPropagation());
  return document.getElementById("map");
}

const rightClick = (id) => {
  const event = new MouseEvent("contextmenu", { bubbles: true, cancelable: true });
  document.getElementById(id).dispatchEvent(event);
  return event;
};

describe("rightClickOn", () => {
  test("blocks the browser's menu on the map and on the app's menu, and closes the app's menu elsewhere", () => {
    const map = page();
    const at = (id) => rightClickOn(document.getElementById(id), map);
    expect(at("tile")).toEqual({ blockBrowserMenu: true, closeAppMenu: true });
    expect(at("label")).toEqual({ blockBrowserMenu: true, closeAppMenu: true });
    expect(at("item")).toEqual({ blockBrowserMenu: true, closeAppMenu: false });
    expect(at("menu")).toEqual({ blockBrowserMenu: true, closeAppMenu: false });
    expect(at("panel")).toEqual({ blockBrowserMenu: false, closeAppMenu: true });
  });

  test("keeps the browser's menu for a field, a link and a popup, on the map or off it", () => {
    const map = page();
    const at = (id) => rightClickOn(document.getElementById(id), map);
    for (const id of ["typing", "popup", "credit", "field"]) {
      expect(at(id)).toEqual({ blockBrowserMenu: false, closeAppMenu: true });
    }
  });

  test("before the map is made only the app's menu is guarded", () => {
    page();
    expect(rightClickOn(document.getElementById("tile"), null).blockBrowserMenu).toBe(false);
    expect(rightClickOn(document.getElementById("item"), null).blockBrowserMenu).toBe(true);
  });

  test("a target that is no element is read by its parent, and none at all blocks nothing", () => {
    const map = page();
    const text = document.getElementById("item").firstChild;
    expect(rightClickOn(text, map)).toEqual({ blockBrowserMenu: true, closeAppMenu: false });
    expect(rightClickOn(null, map)).toEqual({ blockBrowserMenu: false, closeAppMenu: true });
  });
});

describe("useBrowserMenuGuard", () => {
  test("acts before anything on the page can stop the event", () => {
    const map = page();
    const close = vi.fn();
    renderHook(() => useBrowserMenuGuard(map, close));

    // The doghouse stops the event at itself, so the map's own listener never sees it: the guard still blocks it.
    expect(rightClick("label").defaultPrevented).toBe(true);
    expect(close).toHaveBeenCalledTimes(1);

    // A second right-click on the app's menu, which opens under the pointer.
    close.mockClear();
    expect(rightClick("item").defaultPrevented).toBe(true);
    expect(close).not.toHaveBeenCalled();

    // Off the map the browser's menu opens, and the app's menu goes rather than stand under it.
    expect(rightClick("panel").defaultPrevented).toBe(false);
    expect(close).toHaveBeenCalledTimes(1);
  });

  test("is taken away with the app", () => {
    const map = page();
    const close = vi.fn();
    const { unmount } = renderHook(() => useBrowserMenuGuard(map, close));
    unmount();
    expect(rightClick("tile").defaultPrevented).toBe(false);
    expect(close).not.toHaveBeenCalled();
  });
});
