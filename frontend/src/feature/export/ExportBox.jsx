import React, { useRef, useMemo } from "react";
import { Rectangle, Marker } from "react-leaflet";
import L from "leaflet";

/*
 * The LZ card's capture area on the map: a red box with a handle in the middle to move it and one at its
 * south-east corner to resize it. While a handle is held the box is moved by hand (Leaflet's own objects), and
 * the area is given to `onUpdate` once the handle is let go.
 *
 * Nothing handed to react-leaflet may change while a handle is held. A new icon makes it call the marker's
 * setIcon, which ends the drag in progress without a dragend (Leaflet starts its dragging again for the new icon),
 * so the area was never given and the box snapped back to where it was; a new position array moves the handle
 * back under the finger. So the icons are made once, and the positions, style and handlers stay the same objects
 * for as long as the area is the same, however often what is above the box is drawn again (a pack's poll, a toast).
 */

const RESIZE_ICON = new L.DivIcon({
  className: "resize-handle-se",
  html: `<div style="width: 16px; height: 16px; background: white; border: 2px solid red; cursor: nwse-resize;"></div>`,
  iconSize: [16, 16],
  iconAnchor: [8, 8],
});

const MOVE_ICON = new L.DivIcon({
  className: "move-handle",
  html: `<div style="width: 24px; height: 24px; background: rgba(255,255,255,0.8); border: 2px solid #0056b3; border-radius: 4px; display: flex; align-items: center; justify-content: center; cursor: move;">
          <span style="font-size: 16px; color: #0056b3;">✥</span>
         </div>`,
  iconSize: [24, 24],
  iconAnchor: [12, 12],
});

const BOX_STYLE = { color: "red", weight: 2, fillOpacity: 0.1 };

// Standard bounds [[lat1, lng1], [lat2, lng2]], in either order, as north, south, east and west.
const getCoords = (b) => ({
  n: Math.max(b[0][0], b[1][0]),
  s: Math.min(b[0][0], b[1][0]),
  e: Math.max(b[0][1], b[1][1]),
  w: Math.min(b[0][1], b[1][1]),
});

const getCenter = (c) => [(c.n + c.s) / 2, (c.e + c.w) / 2];

const ExportBox = ({ bounds, onUpdate, onDelete, aspectRatio }) => {
  const rectRef = useRef(null);
  const resizeRef = useRef(null);
  const moveRef = useRef(null);

  // What the handlers read when an event comes, so the handlers themselves never change.
  const latest = useRef(null);
  latest.current = { bounds, onUpdate, onDelete, aspectRatio };

  const { n, s, e, w } = getCoords(bounds);
  const box = useMemo(() => [[s, w], [n, e]], [n, s, e, w]);
  const center = useMemo(() => [(n + s) / 2, (e + w) / 2], [n, s, e, w]);
  const corner = useMemo(() => [s, e], [s, e]);

  const handlers = useMemo(() => {
    const commit = () => {
      const rect = rectRef.current;
      if (!rect) return;
      const b = rect.getBounds();
      latest.current.onUpdate("red", [[b.getSouth(), b.getWest()], [b.getNorth(), b.getEast()]]);
    };

    const remove = (event) => {
      // Not the browser's own right-click menu.
      event.originalEvent.stopPropagation();
      event.originalEvent.preventDefault();
      if (window.confirm("Remove the export box?")) latest.current.onDelete?.("red");
    };

    return {
      box: { contextmenu: remove },
      // The south-east corner: the north-west one stays put, and the box keeps the card's shape when it has one.
      resize: {
        drag: (event) => {
          const current = getCoords(latest.current.bounds);
          const anchorLat = current.n;
          const anchorLng = current.w;
          const mouse = event.target.getLatLng();
          const newSouth = mouse.lat;
          let newEast = mouse.lng;
          const ratio = latest.current.aspectRatio;
          if (ratio) {
            const dLat = anchorLat - newSouth; // height
            const latRad = ((anchorLat + newSouth) / 2) * (Math.PI / 180);
            newEast = anchorLng + (dLat * ratio) / Math.cos(latRad); // width = height × ratio
          }
          rectRef.current?.setBounds([[anchorLat, anchorLng], [newSouth, newEast]]);
          moveRef.current?.setLatLng([(anchorLat + newSouth) / 2, (anchorLng + newEast) / 2]);
          // With the shape locked the corner stays on the box, not under the pointer.
          if (ratio) resizeRef.current?.setLatLng([newSouth, newEast]);
        },
        dragend: commit,
        contextmenu: remove,
      },
      // The middle: the whole box goes with it.
      move: {
        drag: (event) => {
          const mouse = event.target.getLatLng();
          const current = getCoords(latest.current.bounds);
          const [lat, lng] = getCenter(current);
          const dLat = mouse.lat - lat;
          const dLng = mouse.lng - lng;
          rectRef.current?.setBounds([[current.s + dLat, current.w + dLng], [current.n + dLat, current.e + dLng]]);
          resizeRef.current?.setLatLng([current.s + dLat, current.e + dLng]);
        },
        dragend: commit,
      },
    };
  }, []);

  return (
    <>
      <Rectangle
        ref={rectRef}
        bounds={box}
        pathOptions={BOX_STYLE}
        // The LZ card's frame, never part of a mission overlay (missionOverlay/captureOverlay.js).
        screenOnly
        eventHandlers={handlers.box}
      />

      <Marker ref={moveRef} position={center} draggable eventHandlers={handlers.move} icon={MOVE_ICON} zIndexOffset={1000} />

      <Marker ref={resizeRef} position={corner} draggable eventHandlers={handlers.resize} icon={RESIZE_ICON} zIndexOffset={1000} />
    </>
  );
};

export default ExportBox;
