import React, { useMemo, useState } from "react";
import api from "../auth/api";
import Dialog from "../ui/Dialog";
import { BusyButton } from "../ui/Spinner";
import { blobError, downloadBlob } from "../../utils/fileDownload";
import { exportBody, exportFileName, exportGroups, threatCount } from "../threats/threatExport";
import { contentPackFiles, contentPackZip, packContents } from "./contentPack";

/*
 * Send to ForeFlight (docs/IOS_PLAN.md §3.6): the whole mission as one ForeFlight content pack, a zip to AirDrop or share to the
 * iPad. Built in the browser (feature/foreflight/contentPack.js) but for the threats, whose terrain masks the server traces into
 * KML (POST /api/threats-kmz, sent only when they are ticked). The choices and each pack's version are kept in this browser.
 *
 * `mission` is contentPack.js's mission; `threatSets` the open sets of threats (none for an account without threats).
 */

const CHOICES_KEY = "ezpz.foreflightPack";
const versionKey = (name) => `ezpz.foreflightPack.version.${name}`;

const readChoices = () => {
  try {
    const saved = JSON.parse(window.localStorage.getItem(CHOICES_KEY) ?? "null");
    if (saved && typeof saved === "object") return saved;
  } catch {
    // An unreadable value is the defaults.
  }
  return { routes: true, lzs: true, measures: true, threats: true, grid: false, points: true };
};

/** The next version of the pack of this name, kept in this browser so a pack sent again is newer. */
export const nextPackVersion = (name) => {
  const last = Number(window.localStorage.getItem(versionKey(name)));
  return Number.isInteger(last) && last > 0 ? last + 1 : 1;
};

const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;

const ForeFlightPackDialog = ({ mission, threatSets = [], notify, onClose }) => {
  const [choices, setChoices] = useState(readChoices);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(null);
  const contents = useMemo(() => packContents(mission), [mission]);
  const threatGroups = useMemo(() => exportGroups(threatSets), [threatSets]);
  const threats = threatCount(threatGroups);

  const rows = [
    ["routes", "Routes", contents.routes ? `${plural(contents.routes, "route")}, ${plural(contents.routePoints, "waypoint")}` : "No routes", contents.routes > 0],
    ["lzs", "LZ/PZs", contents.lzs ? `${plural(contents.lzs, "LZ/PZ")} with ${contents.lzs === 1 ? "its" : "their"} graphics and backstops` : "No LZ/PZs", contents.lzs > 0],
    ["measures", "Control measures", contents.lines ? `${plural(contents.lines, "line")}: FLOTs and phase lines` : "No FLOTs or phase lines", contents.lines > 0],
    ["threats", "Threats", threats ? `${plural(threats, "threat")} with ${threats === 1 ? "its terrain mask" : "their terrain masks"} (made by the server)` : "No threats are open", threats > 0],
    ["grid", "MGRS grid", "Lines over the mission's area", contents.routes + contents.lzs + contents.points > 0],
    ["points", "Local points", contents.points ? `${plural(contents.points, "point")}, as waypoints` : "No local points", contents.points > 0],
  ];
  const chosen = (key) => rows.some(([k, , , available]) => k === key && available) && choices[key] !== false;
  const anything = rows.some(([key]) => chosen(key));

  const toggle = (key) => {
    const next = { ...choices, [key]: !chosen(key) };
    setChoices(next);
    window.localStorage.setItem(CHOICES_KEY, JSON.stringify(next));
  };

  const send = async () => {
    setBusy(true);
    setError(null);
    try {
      let threatsKml = null;
      if (chosen("threats")) {
        const fileName = exportFileName(`${mission.name || "MISSION"} Threats`, "kml");
        const res = await api.post("/threats-kmz", exportBody(threatGroups, fileName, "kml"), { responseType: "text" });
        threatsKml = typeof res.data === "string" ? res.data : await res.data.text();
      }
      const name = mission.name || "MISSION";
      const version = nextPackVersion(name);
      const now = new Date();
      const pack = contentPackFiles(mission, {
        choices: { routes: chosen("routes"), lzs: chosen("lzs"), measures: chosen("measures"), grid: chosen("grid"), points: chosen("points") },
        threatsKml,
        version,
        now,
      });
      const bytes = await contentPackZip(pack, now);
      downloadBlob(new Blob([bytes], { type: "application/zip" }), `${pack.root}.zip`);
      window.localStorage.setItem(versionKey(name), String(version));
      notify?.(pack.skipped.length ? `Content pack made. Left out: ${pack.skipped.join("; ")}.` : "Content pack made. Share it to ForeFlight.");
      onClose();
    } catch (err) {
      setError(await blobError(err, "The content pack could not be made. Try again."));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Dialog
      title="Send to ForeFlight"
      subtitle={`${mission.name || "The mission"} as one ForeFlight content pack: layers and user waypoints.`}
      icon="send"
      onClose={onClose}
      note="Not authorised for CUI or classified information."
      footer={
        <>
          <button type="button" className="ui-btn" onClick={onClose}>Cancel</button>
          <BusyButton className="ui-btn ui-btn--primary" icon="download" busy={busy} disabled={busy || !anything} onClick={send}>
            <span>Download content pack</span>
          </BusyButton>
        </>
      }
    >
      <fieldset style={{ border: 0, margin: 0, padding: 0, display: "grid", gap: 8 }}>
        <legend className="ui-field__label">Send</legend>
        {rows.map(([key, title, text, available]) => (
          <label key={key} className={`ui-choice${chosen(key) ? " ui-choice--selected" : ""}`} aria-disabled={!available || undefined}>
            <input type="checkbox" checked={chosen(key)} disabled={!available || busy} onChange={() => toggle(key)} />
            <span>
              <span className="ui-choice__title">{title}</span>
              <span className="ui-choice__text">{text}</span>
            </span>
          </label>
        ))}
      </fieldset>
      {error && <div role="alert" className="ui-field__hint ui-field__hint--error">{error}</div>}
      <div className="ui-field__hint">
        Open the .zip on the iPad (AirDrop, Mail or Files) and share it to ForeFlight. A pack sent again under the same name is a newer version.
        Only threats go to the server, to have their masks drawn; nothing is kept.
      </div>
    </Dialog>
  );
};

export default ForeFlightPackDialog;
