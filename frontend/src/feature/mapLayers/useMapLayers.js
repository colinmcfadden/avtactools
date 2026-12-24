import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { downloadUrl } from "../../utils/fileDownload";
import { cancelUpload, deleteMapLayer, layerLinks, listMapLayers, mapLayerErrorMessage } from "./mapLayersApi";
import {
  LINK_RETRY_MS,
  apiBase,
  drawnLayers,
  filesOf,
  latLngBoundsOf,
  layersOf,
  libraryLayerKey,
  linksServe,
  missingOf,
  missingWords,
  opacityOf,
  packLayerKey,
  prefOf,
  readPrefs,
  writePrefs,
} from "./mapLayers";
import { sendLayer } from "./sendLayer";

/*
 * Imported map layers on the web (docs/MAP_LAYERS.md §7): the Library's list and the open pack's layers, which of them this browser
 * draws and at what opacity, the signed links their tiles are read from, and the uploads under way.
 *
 * `enabled`: the account has `map_layers`; without it nothing is drawn. `library`: what useMapLayerLibrary gives. `pack`: the open
 * pack's uuid, and `packItems` its items (its layers are every member's to draw). `refreshPack()` asks the pack for what is new, once
 * an upload into it is made.
 *
 * An upload is started from the import review and goes on after it closes: `uploads` lists each with how it stands, and once it is
 * made the layer is switched on and the map goes to it. A tab closed part way leaves the upload on the server, where the same file
 * sent again (the same `clientUuid` or pack item) goes on from what it had, for a day.
 */

const storage = () => (typeof window === "undefined" ? null : window.localStorage);
let uploadCount = 0;
const NONE = [];
const NOTHING = async () => {};

/**
 * The Library's map layers: `{ entries, loading, error, refresh, remove }`, listed once `enabled` (the account has `map_layers`), and
 * nothing of one account's left for the next. Apart from useMapLayers so the packs, which are made before it, can offer them.
 */
export const useMapLayerLibrary = ({ enabled }) => {
  const [entries, setEntries] = useState([]);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState(null);
  const asked = useRef(0);

  const refresh = useCallback(async () => {
    if (!enabled) return;
    const ask = ++asked.current;
    setLoading(true);
    try {
      const list = await listMapLayers();
      if (ask === asked.current) {
        setEntries(Array.isArray(list) ? list : []);
        setError(null);
      }
    } catch (err) {
      if (ask === asked.current) setError(err);
    } finally {
      if (ask === asked.current) setLoading(false);
    }
  }, [enabled]);

  useEffect(() => {
    if (enabled) {
      refresh();
      return;
    }
    asked.current += 1;
    setEntries([]);
    setError(null);
    setLoading(false);
  }, [enabled, refresh]);

  const remove = useCallback(
    async (entry) => {
      await deleteMapLayer(entry.id);
      await refresh();
    },
    [refresh],
  );

  return { entries, loading, error, refresh, remove };
};

export const useMapLayers = ({ enabled, library, pack = null, packItems = NONE, refreshPack, toast } = {}) => {
  const entries = library?.entries ?? NONE;
  const refresh = library?.refresh ?? NOTHING;
  const [prefs, setPrefs] = useState(() => readPrefs(storage()));
  const [links, setLinks] = useState(null);
  const [fit, setFit] = useState(null);
  const [uploads, setUploads] = useState([]);
  // Layers to switch on and go to once they are listed: { key } of a Library record or a pack item just made.
  const [reveal, setReveal] = useState([]);
  const linkAsk = useRef(0);
  const lastLinkAsk = useRef(0);
  const controllers = useRef(new Map());

  // Nothing of one account's left for the next: its uploads stop with it.
  useEffect(() => {
    if (enabled) return;
    linkAsk.current += 1;
    controllers.current.forEach((controller) => controller.abort());
    controllers.current.clear();
    setLinks(null);
    setUploads([]);
    setReveal([]);
  }, [enabled]);

  const layers = useMemo(
    () => (enabled ? layersOf({ library: entries, packItems, pack }) : []),
    [enabled, entries, packItems, pack],
  );
  const drawn = useMemo(() => drawnLayers(layers, prefs), [layers, prefs]);
  const files = useMemo(() => filesOf(layers), [layers]);
  const filesKey = files.join(",");

  const askLinks = useCallback(async () => {
    if (files.length === 0) return;
    const ask = ++linkAsk.current;
    lastLinkAsk.current = Date.now();
    try {
      const answer = await layerLinks(files);
      if (ask === linkAsk.current) setLinks({ ...answer, asked: files });
    } catch {
      // Tried again on the hour, or when a tile fails once these may have ended.
    }
    // filesKey stands for files.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [filesKey]);

  // Links for every layer listed, asked again an hour before they end (a tab woken after hours asks as it is shown).
  useEffect(() => {
    if (!enabled || files.length === 0) return undefined;
    const check = () => {
      if (!linksServe(links, files, Date.now())) askLinks();
    };
    check();
    const timer = setInterval(check, 5 * 60 * 1000);
    const onShow = () => document.visibilityState === "visible" && check();
    document.addEventListener("visibilitychange", onShow);
    return () => {
      clearInterval(timer);
      document.removeEventListener("visibilitychange", onShow);
    };
    // filesKey stands for files.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [enabled, filesKey, links, askLinks]);

  /** A tile failed: new links, if these may have ended, at most once a minute. A tile the file does not hold fails too. */
  const tileFailed = useCallback(() => {
    const ends = Date.parse(links?.expires ?? "");
    if (Number.isFinite(ends) && ends - Date.now() > LINK_RETRY_MS) return;
    if (Date.now() - lastLinkAsk.current < LINK_RETRY_MS) return;
    askLinks();
  }, [links, askLinks]);

  const setPref = useCallback((sha, change) => {
    setPrefs((before) => {
      const next = { ...before, [sha]: { ...prefOf(before, sha), ...change } };
      writePrefs(storage(), next);
      return next;
    });
  }, []);

  const setOn = useCallback((sha, on) => setPref(sha, { on: Boolean(on) }), [setPref]);
  const setOpacity = useCallback((sha, value) => setPref(sha, { opacity: opacityOf(value) }), [setPref]);

  const goTo = useCallback((layer) => {
    if (layer?.tiles) setFit((before) => ({ bounds: latLngBoundsOf(layer.tiles), key: (before?.key ?? 0) + 1 }));
  }, []);

  const missing = useMemo(() => missingOf(links), [links]);

  /** Switches a layer on and goes to it: the Library's Open, a pack row. One whose file the server has not got says so. */
  const show = useCallback(
    (layer) => {
      if (!layer?.tiles) return;
      setOn(layer.tiles.sha256, true);
      goTo(layer);
      if (missing.has(layer.tiles.sha256)) toast?.({ tone: "error", message: missingWords(layer.name) });
    },
    [setOn, goTo, missing, toast],
  );

  const showKey = useCallback((key) => show(layers.find((layer) => layer.key === key)), [show, layers]);

  // An upload made: its layer switched on and gone to once the Library or the pack lists it.
  useEffect(() => {
    if (reveal.length === 0) return;
    const found = reveal.filter((key) => layers.some((layer) => layer.key === key));
    if (found.length === 0) return;
    found.forEach(showKey);
    setReveal((before) => before.filter((key) => !found.includes(key)));
  }, [reveal, layers, showKey]);

  const patchUpload = useCallback((key, change) => setUploads((before) => before.map((u) => (u.key === key ? { ...u, ...change } : u))), []);

  /**
   * Sends a file to be made into a layer: `{ name, clientUuid }` to the Library, or `{ name, pack, item, packName }` into a pack. It
   * goes on in the background; what becomes of it is in `uploads`, and said in a toast.
   */
  const upload = useCallback(
    (file, { name, clientUuid, pack: into, item, packName } = {}) => {
      uploadCount += 1;
      const key = `upload-${Date.now()}-${uploadCount}`;
      const fields = into ? { name, pack: into, item } : { name, client_uuid: clientUuid };
      const entry = { key, name: name || file.name, fileName: file.name, size: file.size, sent: 0, phase: "sending", status: null, where: into ? "pack" : "library", packName, file, fields };
      setUploads((before) => [...before.filter((u) => u.phase !== "done" && u.phase !== "cancelled"), entry]);
      const run = async (target) => {
        const controller = new AbortController();
        controllers.current.set(target.key, controller);
        patchUpload(target.key, { phase: "sending", error: null });
        try {
          const final = await sendLayer({
            file: target.file,
            fields: target.fields,
            signal: controller.signal,
            onStatus: (status, sent) =>
              patchUpload(target.key, { status, sent, name: status.name ?? target.name, phase: status.state === "receiving" ? "sending" : status.state === "done" || status.state === "failed" || status.state === "cancelled" ? status.state : "working" }),
          });
          if (final.state === "done") {
            const result = final.result ?? {};
            if (result.kind === "pack") {
              refreshPack?.();
              setReveal((before) => [...before, packLayerKey(result.pack, result.item)]);
            } else {
              await refresh();
              setReveal((before) => [...before, libraryLayerKey(result.id)]);
            }
            toast?.({ message: `“${final.name ?? target.name}” is ready, switched on in Layers.` });
          } else if (final.state === "failed") {
            patchUpload(target.key, { error: final.error || "The map layer could not be made." });
            toast?.({ tone: "error", message: `“${final.name ?? target.name}” was not made into a map layer. ${final.error ?? ""}`.trim(), duration: 9000 });
          }
        } catch (err) {
          if (controller.signal.aborted) return;
          const why = mapLayerErrorMessage(err);
          patchUpload(target.key, { phase: "failed", error: why });
          toast?.({ tone: "error", message: `“${target.name}” could not be uploaded. ${why}`, duration: 9000 });
        } finally {
          controllers.current.delete(target.key);
        }
      };
      run(entry);
      return key;
    },
    [patchUpload, refresh, refreshPack, toast],
  );

  /** Tries a failed upload again, under the same id, so the server goes on from what it had. */
  const retryUpload = useCallback(
    (key) => {
      const entry = uploads.find((u) => u.key === key);
      if (!entry) return;
      setUploads((before) => before.filter((u) => u.key !== key));
      upload(entry.file, { name: entry.fields.name, clientUuid: entry.fields.client_uuid, pack: entry.fields.pack, item: entry.fields.item, packName: entry.packName });
    },
    [uploads, upload],
  );

  /** Stops an upload and lets the server go of it; one ended is put out of the list. */
  const dismissUpload = useCallback(async (key) => {
    const entry = uploads.find((u) => u.key === key);
    controllers.current.get(key)?.abort();
    setUploads((before) => before.filter((u) => u.key !== key));
    const id = entry?.status?.id;
    if (id && entry.phase !== "done" && entry.phase !== "failed") {
      try {
        await cancelUpload(id);
      } catch {
        // Let go of by the server within a day.
      }
    }
  }, [uploads]);

  /** Downloads a layer's MBTiles, from its signed link: the browser saves it, of any size, as an attachment. */
  const download = useCallback(
    async (layer) => {
      let answer = links;
      if (!answer?.links?.[layer.tiles.sha256] || !linksServe(answer, [layer.tiles.sha256], Date.now())) {
        try {
          answer = await layerLinks([layer.tiles.sha256]);
        } catch (err) {
          toast?.({ tone: "error", message: `“${layer.name}” could not be downloaded. ${mapLayerErrorMessage(err)}` });
          return;
        }
      }
      const link = answer?.links?.[layer.tiles.sha256];
      if (!link) {
        toast?.({ tone: "error", message: missingWords(layer.name) });
        return;
      }
      downloadUrl(`${apiBase()}${link.file}?name=${encodeURIComponent(layer.name)}`, `${layer.name}.mbtiles`);
    },
    [links, toast],
  );

  const shownKeys = useMemo(() => new Set(layers.filter((layer) => prefOf(prefs, layer.tiles.sha256).on).map((layer) => layer.key)), [layers, prefs]);
  const openIds = useMemo(() => new Set(entries.filter((entry) => shownKeys.has(libraryLayerKey(entry.id))).map((entry) => entry.id)), [entries, shownKeys]);
  const layerOf = useCallback((key) => layers.find((layer) => layer.key === key) ?? null, [layers]);

  return {
    enabled,
    layers,
    drawn,
    prefs,
    links,
    missing,
    base: apiBase(),
    fit,
    setOn,
    setOpacity,
    show,
    goTo,
    layerOf,
    tileFailed,
    upload,
    uploads,
    retryUpload,
    dismissUpload,
    download,
    shownKeys,
    openIds,
  };
};

export default useMapLayers;
