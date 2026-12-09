import React, { useId, useMemo, useRef, useState } from "react";
import Dialog from "../ui/Dialog";
import { BusyButton } from "../ui/Spinner";
import { downloadBlob } from "../../utils/fileDownload";
import {
  MISSION_PAPERS, MISSION_SCALES, describeMissionPdf, lzRows, missionGeometry, missionLayout, missionPdfBody, missionPdfFileName,
  navLog, printMissionPdf, threatRows,
} from "./missionPdf";

/*
 * The mission PDF (the top bar's Export menu): what the map shows, printed landscape on the server (missionPdf.js) as an overview of
 * the whole mission, pages at a set scale over the routes and the nav logs, threats and LZ/PZs as tables, for a simulator or a crew's
 * situational awareness. Paper, scale and base map are chosen here (the owner, 2026-12-08); never Mapbox's maps, which may not be
 * printed.
 */

const MAPS = [
  ["topo", "Topo", "USGS's topographic map"],
  ["satellite", "Imagery", "USDA's NAIP imagery (the topographic map outside the lower 48)"],
  ["sectional", "Sectional", "The FAA's VFR charts, a 1:500,000 chart enlarged to the page's scale"],
];
const PAPER_ORDER = ["letter", "tabloid", "a4", "a3"];

const scaleWords = (scale) => `1:${scale.toLocaleString("en-US")}`;
const inches = (n) => n.toLocaleString("en-US", { maximumFractionDigits: 2 });
const kmWords = (inchesOnPaper, scale) => (inchesOnPaper * 0.0254 * scale / 1000).toLocaleString("en-US", { maximumFractionDigits: 1 });

const Choice = ({ name, checked, onChange, title, text, disabled }) => (
  <label className={`ui-choice${checked ? " ui-choice--selected" : ""}`} style={disabled ? { opacity: 0.55, cursor: "default" } : undefined}>
    <input type="radio" name={name} checked={checked} onChange={onChange} disabled={disabled} />
    <span style={{ minWidth: 0 }}>
      <span className="ui-choice__title">{title}</span>
      {text && <span className="ui-choice__text">{text}</span>}
    </span>
  </label>
);

const Group = ({ id, label, children, columns = 180 }) => (
  <div className="ui-field" style={{ marginTop: 14 }}>
    <div className="ui-field__label" id={id}>{label}</div>
    <div role="radiogroup" aria-labelledby={id} style={{ display: "grid", gridTemplateColumns: `repeat(auto-fit, minmax(${columns}px, 1fr))`, gap: 8 }}>
      {children}
    </div>
  </div>
);

const MissionPdfDialog = ({
  routes: routesNow = [],
  flots: flotsNow = [],
  phaseLines: phaseLinesNow = [],
  threats: threatsNow = [],
  lzs: lzsNow = [],
  pointSets: pointSetsNow = [],
  winds = null,
  defaultName = "MISSION",
  onClose,
  notify,
  print = printMissionPdf,
  download = downloadBlob,
}) => {
  const ids = useId();
  // The plan as the dialog opened on it: the app draws again as the map moves, and the pages are not worked out again for that.
  const [plan] = useState(() => ({
    routes: routesNow.filter((route) => route && route.visible !== false),
    threats: threatsNow.filter((t) => t && t.visible !== false),
    lzs: lzsNow,
    geometry: missionGeometry({ routes: routesNow, flots: flotsNow, phaseLines: phaseLinesNow, threats: threatsNow, lzs: lzsNow, pointSets: pointSetsNow }),
  }));
  const [paper, setPaper] = useState("letter");
  const [scale, setScale] = useState(MISSION_SCALES[0]);
  const [map, setMap] = useState("topo");
  const [name, setName] = useState(defaultName);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(null);
  const open = useRef(true);

  const layout = useMemo(() => missionLayout(plan.geometry, paper, scale), [plan.geometry, paper, scale]);
  const counts = useMemo(() => ({
    navLogs: plan.routes.map(navLog).filter(Boolean).length,
    threats: threatRows(plan.threats).length,
    lzs: lzRows(plan.lzs).length,
  }), [plan]);
  const ready = Boolean(layout.overview) && !layout.tooMany;

  const make = async () => {
    setError(null);
    setBusy(true);
    try {
      const shown = name.trim() || defaultName;
      const body = missionPdfBody({ name: shown, paper, scale, map, geometry: plan.geometry, routes: plan.routes, threats: plan.threats, lzs: plan.lzs, winds });
      const blob = await print(body);
      download(blob, missionPdfFileName(shown));
      notify?.(`Mission PDF downloaded · ${describeMissionPdf({ pages: layout.pages.length, scale, ...counts })}`);
      onClose?.();
    } catch (err) {
      if (open.current) setError(err.message);
    } finally {
      if (open.current) setBusy(false);
    }
  };

  const close = () => {
    open.current = false;
    onClose?.();
  };

  const summary = !layout.overview
    ? "Nothing is planned to print: draw a route, an LZ/PZ or a threat first."
    : layout.tooMany
      ? `The routes need ${layout.wanted} pages at ${scaleWords(scale)}; ${MISSION_PAPERS[paper].title} prints ${MISSION_PAPERS[paper].maxPages} at once. Choose 1:100,000 or larger paper.`
      : describeMissionPdf({ pages: layout.pages.length, scale, ...counts });

  return (
    <Dialog
      title="Mission PDF"
      subtitle="The whole mission on landscape pages: an overview, pages at a set scale over the routes with the MGRS grid, and the nav logs, threats and LZ/PZs."
      icon="file"
      width="xwide"
      onClose={busy ? undefined : close}
      dismissible={!busy}
      note="The mission goes to the server once, to be printed; nothing is kept."
      footer={
        <div style={{ display: "flex", gap: 8 }}>
          <button type="button" className="ui-btn" onClick={close} disabled={busy}>Cancel</button>
          <BusyButton className="ui-btn ui-btn--primary" icon="download" busy={busy} disabled={!ready} onClick={make}>
            <span>{busy ? "Printing…" : "Download PDF"}</span>
          </BusyButton>
        </div>
      }
    >
      <Group id={`${ids}-paper`} label="Paper" columns={128}>
        {PAPER_ORDER.map((id) => {
          const p = MISSION_PAPERS[id];
          return (
            <Choice
              key={id}
              name={`${ids}-paper`}
              checked={paper === id}
              onChange={() => setPaper(id)}
              disabled={busy}
              title={p.title}
              text={`${inches(p.width)} × ${inches(p.height)} in, landscape`}
            />
          );
        })}
      </Group>

      <Group id={`${ids}-scale`} label="Pages at">
        {MISSION_SCALES.map((s) => (
          <Choice
            key={s}
            name={`${ids}-scale`}
            checked={scale === s}
            onChange={() => setScale(s)}
            disabled={busy}
            title={scaleWords(s)}
            text={`${kmWords(MISSION_PAPERS[paper].mapWidth, s)} by ${kmWords(MISSION_PAPERS[paper].mapHeight, s)} km a page`}
          />
        ))}
      </Group>

      <Group id={`${ids}-map`} label="Base map">
        {MAPS.map(([id, title, text]) => (
          <Choice key={id} name={`${ids}-map`} checked={map === id} onChange={() => setMap(id)} disabled={busy} title={title} text={text} />
        ))}
      </Group>

      <div className="ui-field" style={{ marginTop: 14 }}>
        <label htmlFor={`${ids}-name`} className="ui-field__label">Name</label>
        <input
          id={`${ids}-name`}
          type="text"
          className="ui-input"
          value={name}
          maxLength={60}
          disabled={busy}
          onChange={(event) => setName(event.target.value)}
        />
        <div className="ui-field__hint">At the top of each page, and the file's name.</div>
      </div>

      <div className={`ui-field__hint${layout.tooMany ? " ui-field__hint--warn" : ""}`} style={{ marginTop: 14 }} aria-live="polite">
        {summary}
      </div>
      {error && <div role="alert" className="ui-field__hint ui-field__hint--error">{error}</div>}
    </Dialog>
  );
};

export default MissionPdfDialog;
