import React, { useId } from "react";
import { LAYER_OPACITY, missingWords, prefOf } from "./mapLayers";
import "./mapLayers.css";

/*
 * The Layers control's *Imported layers* (docs/MAP_LAYERS.md §7): every imported map layer of the Library and the open pack, each
 * with a switch and, while it is on, its opacity. Which are on, and how opaque, are this browser's. A layer in the Library and its
 * copy in a pack are one file, and so one switch (the pack's name is said beside it).
 *
 * `mapLayers`: what useMapLayers gives (`layers`, `prefs`, `missing`, `setOn`, `setOpacity`). Nothing is drawn while there is no
 * layer. One whose file the server has not got is still listed (its record stands) and says so, since the map can draw none of it.
 */

const Opacity = ({ name, value, onChange }) => {
  const id = useId();
  return (
    <div className="map-layer-opacity">
      <label className="map-layer-opacity__label" htmlFor={id}>Opacity</label>
      <input
        id={id}
        className="map-layer-opacity__range"
        type="range"
        min={LAYER_OPACITY.MIN}
        max={LAYER_OPACITY.MAX}
        step={LAYER_OPACITY.STEP}
        value={value}
        aria-label={`${name} opacity`}
        aria-valuetext={`${value} percent`}
        onChange={(event) => onChange(Number(event.target.value))}
      />
      <output className="map-layer-opacity__value" htmlFor={id} aria-hidden="true">{value}%</output>
    </div>
  );
};

const MapLayerSwitches = ({ mapLayers }) => {
  const layers = mapLayers?.layers ?? [];
  if (layers.length === 0) return null;
  // One switch for each file, named for the first layer listed with it.
  const seen = new Set();
  const rows = layers.filter((layer) => {
    if (seen.has(layer.tiles.sha256)) return false;
    seen.add(layer.tiles.sha256);
    return true;
  });
  return (
    <div className="map-layer-imported" role="group" aria-label="Imported map layers">
      <div className="map-layer-imported__title">Imported layers</div>
      <div className="map-layer-imported__list">
        {rows.map((layer) => {
          const { sha256 } = layer.tiles;
          const pref = prefOf(mapLayers.prefs, sha256);
          const gone = mapLayers.missing?.has(sha256);
          const noteId = `map-layer-missing-${sha256}`;
          return (
            <div key={sha256} className="map-layer-imported__row">
              <button
                type="button"
                role="switch"
                aria-checked={pref.on}
                aria-describedby={gone ? noteId : undefined}
                className="map-layer-switch"
                title={layer.where === "pack" ? `${layer.name}, in the open pack` : layer.name}
                onClick={() => mapLayers.setOn(sha256, !pref.on)}
              >
                <span className="map-layer-switch__label map-layer-switch__label--overlay">{layer.name}</span>
                {layer.where === "pack" && <span className="map-layer-imported__where" aria-hidden="true">Pack</span>}
                <span className="map-layer-switch__state" aria-hidden="true">{pref.on ? "On" : "Off"}</span>
                <span className="map-layer-switch__track" aria-hidden="true" />
              </button>
              {gone && (
                <p id={noteId} className="map-layer-imported__missing">
                  {missingWords(layer.name)}
                </p>
              )}
              {pref.on && !gone && <Opacity name={layer.name} value={pref.opacity} onChange={(value) => mapLayers.setOpacity(sha256, value)} />}
            </div>
          );
        })}
      </div>
    </div>
  );
};

export default MapLayerSwitches;
