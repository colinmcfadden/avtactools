import { useEffect, useRef } from "react";
import { useMap } from "react-leaflet";
import L from "leaflet";

/*
 * The imported map layers switched on (docs/MAP_LAYERS.md §7): one Leaflet tile layer for each file, in a pane of their own over the
 * base map (200) and under the KMZ overlays (310), the MGRS grid and everything planned. Each is asked for only within its bounds and
 * its levels (below its least level Leaflet shrinks that level's tiles, past its most it enlarges them), at its opacity. The pane takes
 * no mouse events, so nothing under or over it changes how the map is clicked.
 *
 * `layers`: drawnLayers' list; `links`: the server's answer of signed links; `base`: the API's base the links are under; `fit`:
 * `{ bounds, key }`, where to go when the key changes (a layer opened, or just made). `onExpired()` is told when a tile fails, so new
 * links are asked for if these may have ended (the hook asks at most once a minute).
 *
 * A tile layer is a GridLayer, so the mission overlay's capture takes it off with the base map (captureOverlay.js): the owner's,
 * 2026-12-06, an imported layer is not part of the overlay. The LZ card shows it as the screen does.
 */

export const MAP_LAYER_PANE = "ezpzMapLayerPane";
export const MAP_LAYER_Z_INDEX = 250;

const paneOf = (map) => {
  const pane = map.getPane(MAP_LAYER_PANE) || map.createPane(MAP_LAYER_PANE);
  pane.style.zIndex = String(MAP_LAYER_Z_INDEX);
  pane.style.pointerEvents = "none";
  return pane;
};

const MapLayerTiles = ({ layers = [], links = null, base = "", fit = null, onExpired }) => {
  const map = useMap();
  const made = useRef(new Map());
  const expired = useRef(onExpired);
  expired.current = onExpired;
  const lastFit = useRef(fit?.key ?? null);

  useEffect(() => {
    if (!fit || fit.key === lastFit.current) return;
    lastFit.current = fit.key;
    map.fitBounds(fit.bounds, { padding: [48, 48] });
  }, [map, fit]);

  useEffect(() => {
    paneOf(map);
    const tiles = made.current;
    return () => {
      tiles.forEach((layer) => map.removeLayer(layer));
      tiles.clear();
    };
  }, [map]);

  useEffect(() => {
    const wanted = new Map(layers.filter((layer) => links?.links?.[layer.sha256]).map((layer) => [layer.sha256, layer]));
    made.current.forEach((tileLayer, sha) => {
      if (wanted.has(sha)) return;
      map.removeLayer(tileLayer);
      made.current.delete(sha);
    });
    let order = 1;
    wanted.forEach((layer, sha) => {
      const url = `${base}${links.links[sha].tiles}`;
      let tileLayer = made.current.get(sha);
      if (!tileLayer) {
        tileLayer = L.tileLayer(url, {
          pane: MAP_LAYER_PANE,
          className: "ezpz-map-layer",
          bounds: L.latLngBounds(layer.bounds),
          minNativeZoom: layer.minzoom,
          maxNativeZoom: layer.maxzoom,
          maxZoom: 22,
          opacity: layer.opacity / 100,
          crossOrigin: "anonymous",
          keepBuffer: 1,
        });
        tileLayer.on("tileerror", () => expired.current?.());
        tileLayer.addTo(map);
        made.current.set(sha, tileLayer);
      } else {
        // New links keep the tiles drawn: only those asked for from now come from the new ones.
        if (tileLayer._url !== url) tileLayer.setUrl(url, true);
        tileLayer.setOpacity(layer.opacity / 100);
      }
      tileLayer.setZIndex(order);
      order += 1;
    });
  }, [map, layers, links, base]);

  return null;
};

export default MapLayerTiles;
