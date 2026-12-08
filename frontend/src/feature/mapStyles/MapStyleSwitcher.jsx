import React, { useEffect, useRef, useState } from "react";
import { MAP_STYLES, getMapStyle, previewTileUrl } from "./mapStyles";
import { VFR_STYLE_ID, chartPreviewUrl } from "../vfrCharts/vfrCharts";
import { DEFAULT_TICK_INTERVAL, intervalText, TICK_INTERVALS } from "../routeTicks/routeTicks";
import MapLayerSwitches from "../mapLayers/MapLayerSwitches";
import "./MapStyleSwitcher.css";

/**
 * Google-Maps-style base map picker, floating over the bottom-left of the
 * map. Collapsed it shows the active style's thumbnail; clicking it fans out
 * one tile per entry in MAP_STYLES.
 *
 * Below the tiles, the MGRS grid's switch (when setShowMgrsGrid is given). The
 * grid goes over any base map, and while it is on the collapsed button says so,
 * so lines on the map are never a mystery. Then the route doghouses' switch (when setShowRouteDoghouses is given), the
 * route ticks' switch and, while they are on, their interval (when setShowRouteTicks is given), and under that, a switch
 * for each map overlay open, and last the imported map layers (`mapLayers`, feature/mapLayers), each with its opacity.
 */
const MapStyleSwitcher = ({
  mapStyle,
  setMapStyle,
  showMgrsGrid = false,
  setShowMgrsGrid,
  showRouteDoghouses = true,
  setShowRouteDoghouses,
  showRouteTicks = true,
  setShowRouteTicks,
  routeTickInterval = DEFAULT_TICK_INTERVAL,
  setRouteTickInterval,
  vfrCharts,
  overlays = [],
  onToggleOverlay,
  mapLayers,
}) => {
  const [open, setOpen] = useState(false);
  const containerRef = useRef(null);

  useEffect(() => {
    if (!open) return;
    const onPointerDown = (e) => {
      if (!containerRef.current?.contains(e.target)) setOpen(false);
    };
    document.addEventListener("pointerdown", onPointerDown);
    return () => document.removeEventListener("pointerdown", onPointerDown);
  }, [open]);

  const active = getMapStyle(mapStyle);

  // The VFR thumbnail is a tile the map would draw: none until the server has said whose charts those are.
  const previewOf = (style) => {
    if (style.id !== VFR_STYLE_ID || !vfrCharts) return previewTileUrl(style);
    if (!vfrCharts.known) return undefined;
    return vfrCharts.live ? chartPreviewUrl(vfrCharts.live) : previewTileUrl(style);
  };

  return (
    <div className="map-style-switcher" ref={containerRef}>
      <button
        type="button"
        className="map-style-toggle"
        onClick={() => setOpen((o) => !o)}
        title={setShowMgrsGrid ? "Change map type or show the MGRS grid" : "Change map type"}
        aria-label={showMgrsGrid ? "Layers, MGRS grid on" : "Layers"}
        aria-expanded={open}
      >
        <img src={previewOf(active)} alt="" draggable={false} />
        {showMgrsGrid && (
          <span className="map-style-toggle__badge" aria-hidden="true">MGRS</span>
        )}
        <span>Layers</span>
      </button>

      {open && (
        <div className="map-style-panel">
          <div className="map-style-options">
            {MAP_STYLES.map((style) => (
              <button
                key={style.id}
                className={`map-style-option ${style.id === active.id ? "active" : ""}`}
                onClick={() => {
                  setMapStyle(style.id);
                  setOpen(false);
                }}
              >
                <img src={previewOf(style)} alt="" draggable={false} />
                <span>{style.label}</span>
              </button>
            ))}
          </div>
          {/* Stays open when flipped, so the change can be seen before the next. */}
          {setShowMgrsGrid && (
            <button
              type="button"
              role="switch"
              aria-checked={showMgrsGrid}
              className="map-layer-switch"
              onClick={() => setShowMgrsGrid(!showMgrsGrid)}
            >
              <span className="map-layer-switch__label">MGRS grid</span>
              <span className="map-layer-switch__state" aria-hidden="true">
                {showMgrsGrid ? "On" : "Off"}
              </span>
              <span className="map-layer-switch__track" aria-hidden="true" />
            </button>
          )}
          {setShowRouteDoghouses && (
            <button
              type="button"
              role="switch"
              aria-checked={showRouteDoghouses}
              className="map-layer-switch"
              title="A doghouse on each leg of the routes shown, from the route's plan"
              onClick={() => setShowRouteDoghouses(!showRouteDoghouses)}
            >
              <span className="map-layer-switch__label">Route doghouses</span>
              <span className="map-layer-switch__state" aria-hidden="true">
                {showRouteDoghouses ? "On" : "Off"}
              </span>
              <span className="map-layer-switch__track" aria-hidden="true" />
            </button>
          )}
          {setShowRouteTicks && (
            <button
              type="button"
              role="switch"
              aria-checked={showRouteTicks}
              className="map-layer-switch"
              title="A tick on the routes shown at each interval of flight, from the route's plan, with the time it is reached"
              onClick={() => setShowRouteTicks(!showRouteTicks)}
            >
              <span className="map-layer-switch__label">Route ticks</span>
              <span className="map-layer-switch__state" aria-hidden="true">
                {showRouteTicks ? "On" : "Off"}
              </span>
              <span className="map-layer-switch__track" aria-hidden="true" />
            </button>
          )}
          {setShowRouteTicks && showRouteTicks && setRouteTickInterval && (
            <div className="map-layer-switch-intervals" role="group" aria-label="Route tick interval">
              {TICK_INTERVALS.map((seconds) => (
                <button
                  key={seconds}
                  type="button"
                  aria-pressed={seconds === routeTickInterval}
                  className="map-layer-switch-interval"
                  onClick={() => setRouteTickInterval(seconds)}
                >
                  {intervalText(seconds)}
                </button>
              ))}
            </div>
          )}
          {overlays.length > 0 && (
            <div className="map-layer-overlays" role="group" aria-label="Map overlays">
              {overlays.map((overlay) => (
                <button
                  key={overlay.id}
                  type="button"
                  role="switch"
                  aria-checked={overlay.visible}
                  className="map-layer-switch"
                  title={overlay.name}
                  onClick={() => onToggleOverlay(overlay.id)}
                >
                  <span className="map-layer-switch__label map-layer-switch__label--overlay">{overlay.name}</span>
                  <span className="map-layer-switch__state" aria-hidden="true">
                    {overlay.visible ? "On" : "Off"}
                  </span>
                  <span className="map-layer-switch__track" aria-hidden="true" />
                </button>
              ))}
            </div>
          )}
          <MapLayerSwitches mapLayers={mapLayers} />
        </div>
      )}
    </div>
  );
};

export default MapStyleSwitcher;
