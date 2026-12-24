import React from "react";
import Icon from "../ui/Icon";
import { uploadFraction, uploadWords } from "./mapLayers";
import "./mapLayers.css";

/*
 * The Imports panel's map layers being made (docs/MAP_LAYERS.md §7): each upload with how it stands (sending, waiting, making tiles),
 * a bar of how far it is, *Stop* while it goes, and *Try again* or *Dismiss* once it has ended. A layer made is in the Library, or
 * the pack, and in Layers; its row says so until dismissed.
 */

const MapLayerUploads = ({ uploads = [], onRetry, onDismiss }) => {
  if (uploads.length === 0) return null;
  return (
    <>
      <div className="imports__group">
        <div className="ui-label">
          Map layers being made
          <span className="ui-label__count">{uploads.length}</span>
        </div>
      </div>
      <div className="shell-list" aria-live="polite">
        {uploads.map((upload) => {
          const ended = upload.phase === "done" || upload.phase === "failed";
          const where = upload.where === "pack" ? upload.packName ?? "the pack" : "your Library";
          const words = upload.phase === "done" ? `Ready, in ${where} and in Layers` : uploadWords(upload);
          return (
            <div key={upload.key} className="map-layer-upload">
              <span className="map-layer-upload__name" title={upload.fileName}>{upload.name}</span>
              <span className={`map-layer-upload__state${upload.phase === "failed" ? " map-layer-upload__state--error" : ""}`}>{words}</span>
              <span className="map-layer-upload__actions">
                {upload.phase === "failed" && (
                  <button type="button" className="ui-btn ui-btn--30" onClick={() => onRetry(upload.key)}>
                    <Icon name="refresh" size={13} />
                    <span>Try again</span>
                  </button>
                )}
                <button
                  type="button"
                  className="ui-btn ui-btn--ghost ui-btn--30 ui-btn--square"
                  aria-label={ended ? `Dismiss ${upload.name}` : `Stop sending ${upload.name}`}
                  title={ended ? "Dismiss" : "Stop"}
                  onClick={() => onDismiss(upload.key)}
                >
                  <Icon name="x" size={14} />
                </button>
              </span>
              {!ended && (
                <span
                  className="map-layer-upload__bar"
                  role="progressbar"
                  aria-label={`${upload.name}: ${words}`}
                  aria-valuemin={0}
                  aria-valuemax={100}
                  aria-valuenow={Math.round(100 * uploadFraction(upload))}
                >
                  <span style={{ width: `${Math.round(100 * uploadFraction(upload))}%` }} />
                </span>
              )}
            </div>
          );
        })}
      </div>
    </>
  );
};

export default MapLayerUploads;
