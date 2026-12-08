import { act, createEvent, fireEvent, render } from "@testing-library/react";
import React from "react";
import { MapContainer } from "react-leaflet";
import ExportBox from "./ExportBox";

// Real Leaflet, dragged the way a mouse drags it: down on a handle, then moves and up over the page (Leaflet listens on the document).
const BOUNDS = [[34.4975, -84.2036], [34.5025, -84.1964]];
const RATIO = 663 / 555;

const onMap = (props) => (
  <MapContainer center={[34.5, -84.2]} zoom={16}>
    <ExportBox bounds={BOUNDS} onDelete={() => {}} aspectRatio={RATIO} {...props} />
  </MapContainer>
);

const handle = (container, cls) => container.querySelector(`.leaflet-marker-pane .${cls}`);
// Where Leaflet has put a handle (left and top in jsdom, which has no 3D transforms).
const spot = (el) => `${el.style.left},${el.style.top}`;

// Leaflet starts a drag only for the main button as `which` says it, which jsdom's events do not carry.
const press = (el, x, y) => {
  const down = createEvent.mouseDown(el, { button: 0, clientX: x, clientY: y });
  Object.defineProperty(down, "which", { value: 1 });
  fireEvent(el, down);
};
const moveTo = (x, y) => fireEvent.mouseMove(document.body, { clientX: x, clientY: y });
const release = (x, y) => fireEvent.mouseUp(document.body, { clientX: x, clientY: y });
// Leaflet moves the handle in an animation frame.
const frame = () => act(() => new Promise((resolve) => setTimeout(resolve, 40)));

const centre = (bounds) => [(bounds[0][0] + bounds[1][0]) / 2, (bounds[0][1] + bounds[1][1]) / 2];

describe("ExportBox", () => {
  it("gives the moved area when the handle is let go", async () => {
    const onUpdate = vi.fn();
    const { container } = render(onMap({ onUpdate }));
    press(handle(container, "move-handle"), 200, 200);
    moveTo(260, 250);
    await frame();
    release(260, 250);
    await frame();

    expect(onUpdate).toHaveBeenCalledTimes(1);
    expect(centre(onUpdate.mock.calls[0][1])[0]).toBeLessThan(centre(BOUNDS)[0]);
  });

  it("keeps a move whatever re-draws it while the handle is held", async () => {
    const onUpdate = vi.fn();
    const { container, rerender } = render(onMap({ onUpdate }));
    const move = handle(container, "move-handle");
    press(move, 200, 200);
    moveTo(240, 230);
    await frame();
    // Anything above the box drawn again mid-drag (a pack's poll, a toast, the readout): a new update function, as App
    // makes on every render, and the same bounds.
    rerender(onMap({ onUpdate: (...args) => onUpdate(...args) }));
    moveTo(260, 250);
    await frame();
    release(260, 250);
    await frame();

    expect(onUpdate).toHaveBeenCalledTimes(1);
    const [id, moved] = onUpdate.mock.calls[0];
    expect(id).toBe("red");
    // South-west then north-east, moved down and to the right (south and east), the same size.
    const [lat, lng] = centre(moved);
    const [lat0, lng0] = centre(BOUNDS);
    expect(lat).toBeLessThan(lat0);
    expect(lng).toBeGreaterThan(lng0);
    expect(moved[1][0] - moved[0][0]).toBeCloseTo(BOUNDS[1][0] - BOUNDS[0][0], 9);
    expect(moved[1][1] - moved[0][1]).toBeCloseTo(BOUNDS[1][1] - BOUNDS[0][1], 9);
  });

  it("keeps a resize whatever re-draws it while the corner is held", async () => {
    const onUpdate = vi.fn();
    const { container, rerender } = render(onMap({ onUpdate }));
    const corner = handle(container, "resize-handle-se");
    press(corner, 300, 300);
    moveTo(330, 340);
    await frame();
    rerender(onMap({ onUpdate: (...args) => onUpdate(...args) }));
    moveTo(350, 360);
    await frame();
    release(350, 360);
    await frame();

    expect(onUpdate).toHaveBeenCalledTimes(1);
    const [, resized] = onUpdate.mock.calls[0];
    // The north-west corner stays where it was; the box grows to the south.
    expect(resized[1][0]).toBeCloseTo(BOUNDS[1][0], 9);
    expect(resized[0][1]).toBeCloseTo(BOUNDS[0][1], 9);
    expect(resized[0][0]).toBeLessThan(BOUNDS[0][0]);
  });

  it("stays where it was dropped when the app keeps the area, drawn again mid-drag", async () => {
    // As App keeps it: the area in state, given back as the box's bounds.
    const Kept = ({ tick }) => {
      const [area, setArea] = React.useState(BOUNDS);
      return (
        <MapContainer center={[34.5, -84.2]} zoom={16}>
          <ExportBox bounds={area} onUpdate={(id, next) => setArea(next)} onDelete={() => {}} aspectRatio={RATIO} key="box" />
          <span data-tick={tick} />
        </MapContainer>
      );
    };
    const { container, rerender } = render(<Kept tick={0} />);
    const move = handle(container, "move-handle");
    const start = spot(move);
    press(move, 200, 200);
    moveTo(240, 230);
    await frame();
    rerender(<Kept tick={1} />);
    moveTo(260, 250);
    await frame();
    const dropped = spot(handle(container, "move-handle"));
    release(260, 250);
    await frame();

    expect(dropped).not.toBe(start);
    expect(spot(handle(container, "move-handle"))).toBe(dropped);
  });

  it("follows bounds changed from outside once no handle is held", () => {
    const { container, rerender } = render(onMap({ onUpdate: vi.fn() }));
    const before = spot(handle(container, "move-handle"));
    const elsewhere = [[34.49, -84.21], [34.495, -84.203]];
    rerender(onMap({ onUpdate: vi.fn(), bounds: elsewhere }));
    expect(spot(handle(container, "move-handle"))).not.toBe(before);
  });
});
