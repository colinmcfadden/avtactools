import { act, render, screen, waitFor } from "@testing-library/react";
import { ToastProvider } from "./feature/ui/Toast";
import App from "./App";

/*
 * The browser's right-click menu never opens over the map or the app's own menu (feature/mapMenu/browserMenu.js),
 * as App wires it: the map hands App its Leaflet map, whose container is what the guard watches. The map stands in
 * for itself, with a container that holds a doghouse keeping its events from the map, as Leaflet's are kept.
 */

window.matchMedia ??= (query) => ({ matches: false, media: query, addEventListener() {}, removeEventListener() {}, addListener() {}, removeListener() {} });
global.ResizeObserver ??= class { observe() {} unobserve() {} disconnect() {} };
window.scrollTo = () => {};

let map = null;
vi.mock("./components/MapView", () => ({ default: (props) => { map = props; return null; } }));
vi.mock("./feature/auth/AuthContext", () => ({
  useAuth: () => ({ user: { id: 1, email: "pilot@local.ezpz.test", name: "Test Pilot", is_admin: true, access_ok: true, features: {} }, isLoading: false, logout: () => {} }),
  AuthProvider: ({ children }) => children,
}));
vi.mock("./feature/auth/api", () => {
  const empty = () => Promise.resolve({ data: [] });
  const api = { get: vi.fn(empty), post: vi.fn(empty), put: vi.fn(empty), patch: vi.fn(empty), delete: vi.fn(empty), interceptors: { request: { use() {} }, response: { use() {} } }, defaults: {} };
  return { default: api, api };
});

const leafletMap = () => {
  const container = document.createElement("div");
  container.className = "leaflet-container";
  container.innerHTML = '<span class="dh-input">RP1</span>';
  container.firstChild.addEventListener("contextmenu", (event) => event.stopPropagation());
  document.body.appendChild(container);
  return {
    getContainer: () => container,
    getCenter: () => ({ lat: 34.5, lng: -84.1, wrap() { return this; } }),
    getZoom: () => 12,
    getMaxZoom: () => 20,
    getMinZoom: () => 2,
    on() {},
    off() {},
    zoomIn() {},
    zoomOut() {},
  };
};

const rightClick = (element) => {
  const event = new MouseEvent("contextmenu", { bubbles: true, cancelable: true });
  act(() => { element.dispatchEvent(event); });
  return event;
};

const menuOpened = async () => {
  act(() => map.handleMapRightClick(34.5, -84.1, 200, 200));
  return screen.findByRole("button", { name: "Set as Target" });
};

describe("the browser's right-click menu in the app", () => {
  it("never opens over the app's menu, on the map or on the menu itself", async () => {
    render(<ToastProvider><App /></ToastProvider>);
    await waitFor(() => expect(map).not.toBeNull());
    const leaflet = leafletMap();
    act(() => map.onMap(leaflet));

    // A second right-click lands on the menu, which opens under the pointer: nothing opens, and the menu stays.
    const item = await menuOpened();
    expect(rightClick(item).defaultPrevented).toBe(true);
    expect(screen.getByRole("button", { name: "Set as Target" })).toBeTruthy();

    // A doghouse keeps its events from the map, so the map's own listener never sees the click.
    expect(rightClick(leaflet.getContainer().firstChild).defaultPrevented).toBe(true);
    await waitFor(() => expect(screen.queryByRole("button", { name: "Set as Target" })).toBeNull());
  });

  it("opens off the map, and the app's menu goes rather than stand under it", async () => {
    render(<ToastProvider><App /></ToastProvider>);
    await waitFor(() => expect(map).not.toBeNull());
    act(() => map.onMap(leafletMap()));

    await menuOpened();
    const [undo] = screen.getAllByRole("button", { name: /undo/i });
    expect(rightClick(undo).defaultPrevented).toBe(false);
    await waitFor(() => expect(screen.queryByRole("button", { name: "Set as Target" })).toBeNull());
  });
});
