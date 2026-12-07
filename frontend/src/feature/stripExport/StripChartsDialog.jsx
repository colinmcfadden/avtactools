import React, { useId, useMemo, useRef, useState } from "react";
import Dialog from "../ui/Dialog";
import { BusyButton } from "../ui/Spinner";
import { downloadBlob } from "../../utils/fileDownload";
import { EXPORT_STRIP_SCALES } from "../brief/compile";
import { intervalText } from "../routeTicks/routeTicks";
import { describeStrips, exportStrips, layerUnder, printStrips, routeReady, routeRef, stripLayout, stripsFileName } from "./stripExport";

/*
 * Strip charts (the top bar's Export menu): the routes on the map as kneeboard strips, printed by the server (stripExport.js).
 * What goes on them follows what the map shows unless changed here: the map layers switched on (a crew's own 1:50,000 sheet,
 * at its opacity), and the doghouses and tick marks as the Layers control has them (the owner, 2026-12-07).
 */

const MAPS = [
  ["topo", "Topo", "USGS's topographic map"],
  ["satellite", "Imagery", "USDA's NAIP imagery (the topographic map outside the lower 48)"],
  ["sectional", "Sectional", "The FAA's VFR charts"],
];
const PAPERS = [["letter", "Letter"], ["a4", "A4"]];
const PER_PAGE = [
  [1, "One a page", "a portrait page"],
  [2, "Two a page", "kneeboard cards, side by side on a landscape page, to cut in half"],
  [3, "Three a page", "the brief's narrow strips, to cut out"],
];

const scaleWords = (scale) => `1:${scale.toLocaleString("en-US")}`;
const cmWords = (cm) => cm.toLocaleString("en-US", { maximumFractionDigits: 1 });
const kmWords = (cm, scale) => ((cm / 100) * scale / 1000).toLocaleString("en-US", { maximumFractionDigits: 2 });
const groundWords = (scale, size) => `${kmWords(size.length, scale)} km along the route by ${kmWords(size.width, scale)} km across`;

const Choice = ({ type = "radio", name, checked, onChange, title, text, disabled }) => (
  <label className={`ui-choice${checked ? " ui-choice--selected" : ""}`} style={disabled ? { opacity: 0.55, cursor: "default" } : undefined}>
    <input type={type} name={name} checked={checked} onChange={onChange} disabled={disabled} />
    <span style={{ minWidth: 0 }}>
      <span className="ui-choice__title">{title}</span>
      {text && <span className="ui-choice__text">{text}</span>}
    </span>
  </label>
);

const Group = ({ id, label, children, radio = true, columns = 200 }) => (
  <div className="ui-field" style={{ marginTop: 14 }}>
    <div className="ui-field__label" id={id}>{label}</div>
    <div role={radio ? "radiogroup" : "group"} aria-labelledby={id} style={{ display: "grid", gridTemplateColumns: `repeat(auto-fit, minmax(${columns}px, 1fr))`, gap: 8 }}>
      {children}
    </div>
  </div>
);

const StripChartsDialog = ({
  routes: routesNow = [],
  stops: stopsNow = [],
  threats: threatsNow = [],
  layers: layersNow = [],
  showDoghouses = false,
  showTicks = false,
  tickInterval,
  defaultName = "ROUTES",
  onClose,
  notify,
  print = printStrips,
  download = downloadBlob,
}) => {
  const ids = useId();
  // The plan as the dialog opened on it: the app draws again as the map moves, and the strips are not cut again for that.
  const [{ routes, stops, threats, layers }] = useState(() => ({ routes: routesNow, stops: stopsNow, threats: threatsNow, layers: layersNow }));
  const [picked, setPicked] = useState(() => new Set(routes.filter(routeReady).map(routeRef)));
  const [scale, setScale] = useState(100000);
  const [map, setMap] = useState("topo");
  const [paper, setPaper] = useState("letter");
  const [perPage, setPerPage] = useState(2);
  const [doghouses, setDoghouses] = useState(showDoghouses);
  const [ticks, setTicks] = useState(showTicks);
  const [layerPicks, setLayerPicks] = useState({});
  const [name, setName] = useState(defaultName);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(null);
  const open = useRef(true);

  const chosen = useMemo(() => routes.filter((route) => routeReady(route) && picked.has(routeRef(route))), [routes, picked]);
  const layout = stripLayout(paper, perPage);
  const size = useMemo(() => ({ width: layout.width, length: layout.length }), [layout]);
  const { strips, problems } = useMemo(
    () => exportStrips(chosen, { scale, size, max: layout.max, stops, threats, doghouses, ticks, tickInterval }),
    [chosen, scale, size, layout.max, stops, threats, doghouses, ticks, tickInterval],
  );
  const under = useMemo(() => new Map(layers.map((layer) => [layer.sha256, layerUnder(layer, strips)])), [layers, strips]);
  const layerOn = (layer) => Boolean(under.get(layer.sha256)) && (layerPicks[layer.sha256] ?? true);

  const toggleRoute = (ref) => setPicked((now) => {
    const next = new Set(now);
    if (next.has(ref)) next.delete(ref);
    else next.add(ref);
    return next;
  });

  const make = async () => {
    setError(null);
    setBusy(true);
    try {
      const blob = await print({
        name: name.trim() || defaultName,
        map,
        paper,
        perPage,
        scale,
        strips,
        layers: layers.filter(layerOn).map(({ sha256, opacity, name: layerName }) => ({ sha256, opacity, name: layerName })),
      });
      download(blob, stripsFileName(name.trim() || defaultName));
      notify?.(`Strip charts downloaded · ${describeStrips(strips, perPage)}`);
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

  return (
    <Dialog
      title="Strip charts"
      subtitle="The routes on the map cut into strips for a kneeboard, the direction of flight up, with the MGRS grid."
      icon="route"
      width="xwide"
      onClose={busy ? undefined : close}
      dismissible={!busy}
      note="The strips go to the server once, to be printed; nothing is kept."
      footer={
        <div style={{ display: "flex", gap: 8 }}>
          <button type="button" className="ui-btn" onClick={close} disabled={busy}>Cancel</button>
          <BusyButton className="ui-btn ui-btn--primary" icon="download" busy={busy} disabled={strips.length === 0} onClick={make}>
            <span>{busy ? "Printing…" : "Download PDF"}</span>
          </BusyButton>
        </div>
      }
    >
      <Group id={`${ids}-routes`} label="Routes" radio={false} columns={220}>
        {routes.length === 0 && <div className="ui-field__hint">No routes are shown on the map. Draw or open one first.</div>}
        {routes.map((route) => {
          const ref = routeRef(route);
          const ready = routeReady(route);
          return (
            <Choice
              key={ref}
              type="checkbox"
              checked={ready && picked.has(ref)}
              onChange={() => toggleRoute(ref)}
              disabled={!ready || busy}
              title={String(route.name || "").trim() || "ROUTE"}
              text={ready ? null : "Needs two named points to be cut into strips."}
            />
          );
        })}
      </Group>

      <Group id={`${ids}-per-page`} label="Strips a page">
        {PER_PAGE.map(([n, title, text]) => {
          const { width, length } = stripLayout(paper, n);
          return (
            <Choice
              key={n}
              name={`${ids}-per-page`}
              checked={perPage === n}
              onChange={() => setPerPage(n)}
              disabled={busy}
              title={title}
              text={`${cmWords(width)} by ${cmWords(length)} cm, ${text}`}
            />
          );
        })}
      </Group>

      <Group id={`${ids}-paper`} label="Paper">
        {PAPERS.map(([id, title]) => (
          <Choice key={id} name={`${ids}-paper`} checked={paper === id} onChange={() => setPaper(id)} disabled={busy} title={title} />
        ))}
      </Group>

      <Group id={`${ids}-scale`} label="Scale">
        {EXPORT_STRIP_SCALES.map((s) => (
          <Choice
            key={s}
            name={`${ids}-scale`}
            checked={scale === s}
            onChange={() => setScale(s)}
            disabled={busy}
            title={scaleWords(s)}
            text={`${groundWords(s, layout)} a strip${s === 25000 || s === 50000 ? ` · as a ${scaleWords(s)} sheet` : ""}`}
          />
        ))}
      </Group>

      <Group id={`${ids}-map`} label="Base map">
        {MAPS.map(([id, title, text]) => (
          <Choice key={id} name={`${ids}-map`} checked={map === id} onChange={() => setMap(id)} disabled={busy} title={title} text={text} />
        ))}
      </Group>

      <Group id={`${ids}-layers`} label="Map layers over it" radio={false} columns={220}>
        {layers.length === 0 && (
          <div className="ui-field__hint">None switched on. A map layer you imported (a 1:50,000 sheet) is printed over the base map when it is on in Layers.</div>
        )}
        {layers.map((layer) => {
          const reaches = Boolean(under.get(layer.sha256));
          return (
            <Choice
              key={layer.sha256}
              type="checkbox"
              checked={layerOn(layer)}
              onChange={() => setLayerPicks((now) => ({ ...now, [layer.sha256]: !layerOn(layer) }))}
              disabled={!reaches || busy}
              title={layer.name || "Map layer"}
              text={reaches ? `At ${layer.opacity}% opacity, as the map shows it` : "Not under these strips"}
            />
          );
        })}
      </Group>

      <Group id={`${ids}-marks`} label="On the strips" radio={false} columns={220}>
        <Choice
          type="checkbox"
          checked={doghouses}
          onChange={() => setDoghouses((on) => !on)}
          disabled={busy}
          title="Doghouses"
          text="Each leg's course, time, distance and airspeed, beside its line, in place of the leg notes"
        />
        <Choice
          type="checkbox"
          checked={ticks}
          onChange={() => setTicks((on) => !on)}
          disabled={busy}
          title="Tick marks"
          text={`Every ${intervalText(tickInterval ?? 30)} of flight, as the map shows them (the interval is set in Layers)`}
        />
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

      <div className="ui-field__hint" style={{ marginTop: 14 }} aria-live="polite">
        {strips.length ? describeStrips(strips, perPage) : "No strips: choose a route with two named points."}
      </div>
      {problems.map((problem) => (
        <div key={`${problem.ref}:${problem.message}`} className="ui-field__hint ui-field__hint--warn">{problem.message}</div>
      ))}
      {error && <div role="alert" className="ui-field__hint ui-field__hint--error">{error}</div>}
    </Dialog>
  );
};

export default StripChartsDialog;
