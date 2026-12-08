import { useEffect, useMemo } from "react";
import { useMap } from "react-leaflet";
import L from "leaflet";
import { DEFAULT_TICK_INTERVAL, routeTicks, ticksShown } from "./routeTicks";
import "./routeTicks.css";

// Under the route points and the doghouses wherever they meet: a tick is the least of the three.
const UNDER = -10000;

// A bar across the line and the tick's time on the left of the way flown, both turned to the stretch of line it is on (so
// the time reads upright with the map turned track-up, as the doghouses do). The label is the module's own text (digits,
// colons and a plus), never anyone's input.
const iconOf = (tick) =>
  L.divIcon({
    className: "route-tick",
    iconSize: [0, 0],
    iconAnchor: [0, 0],
    html: `<div class="route-tick__turn" style="transform: rotate(${tick.bearing}deg)">`
      + `<span class="route-tick__bar"></span><span class="route-tick__label">${tick.label}</span></div>`,
  });

/**
 * Tick marks along the routes shown, every interval of flight by the route's plan (routeTicks.js). Markers that take no
 * click (the route's line and points under them keep theirs), only for the routes the zoom has room for (none zoomed out),
 * made again when a zoom changes that, in the same call, so a mission overlay that sets the view and draws at once finds
 * them as that zoom has them.
 */
const RouteTickLayer = ({ routes, shown = true, interval = DEFAULT_TICK_INTERVAL }) => {
  const map = useMap();
  const ticks = useMemo(() => (shown ? routeTicks(routes, interval) : []), [routes, shown, interval]);

  useEffect(() => {
    if (ticks.length === 0) return undefined;
    let group = null;
    let drawnFor = null;
    const draw = () => {
      const drawn = ticksShown(ticks, map.getZoom());
      const signature = JSON.stringify([...drawn]);
      if (signature === drawnFor) return;
      drawnFor = signature;
      const markers = [];
      for (const tick of ticks) {
        if (!drawn.get(tick.routeId)) continue;
        markers.push(L.marker([tick.lat, tick.lon], {
          icon: iconOf(tick),
          interactive: false,
          keyboard: false,
          zIndexOffset: UNDER,
        }));
      }
      group?.remove();
      group = L.layerGroup(markers).addTo(map);
    };
    draw();
    map.on("zoom zoomend viewreset", draw);
    return () => {
      map.off("zoom zoomend viewreset", draw);
      group?.remove();
    };
  }, [map, ticks]);

  return null;
};

export default RouteTickLayer;
