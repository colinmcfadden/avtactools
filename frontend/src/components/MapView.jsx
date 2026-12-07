import React, { useEffect, useMemo, useRef } from "react";
import {
  MapContainer,
  TileLayer,
  Marker,
  Popup,
  Polygon,
  useMap,
  Tooltip,
  CircleMarker,
} from "react-leaflet";
import LZDimensions from "./LZDimensions";
import L from "leaflet";
import "leaflet/dist/leaflet.css";
import markerIcon2x from "leaflet/dist/images/marker-icon-2x.png";
import markerIcon from "leaflet/dist/images/marker-icon.png";
import markerShadow from "leaflet/dist/images/marker-shadow.png";
import { useMapEvents, Polyline } from "react-leaflet";
import PZMarker from "../feature/pzMarker/PZMarker";
import UnitMarker from "../feature/unit/UnitMarker";
import SectorMarker from "../feature/sectorsOfFire/SectorMarker";
import ExportBox from "../feature/export/ExportBox";
import Doghouse from "../feature/doghouses/Doghouse";
import Helicopter from "../feature/helicopters/Helicopter";
import GoAroundMarker from "../feature/goAround/GoAround";
import Backstop from "../feature/backstops/Backstop";
import { BACKSTOP_CASING, BACKSTOP_LINE, BACKSTOP_RED } from "../feature/backstops/backstopStyle";
import Flot from "../feature/flot/Flot";
import PhaseLine from "../feature/phaseLines/PhaseLine";
import { PHASE_LINE_CASING, PHASE_LINE_COLOR } from "../feature/phaseLines/phaseLineStyle";
import ExportHandler from "../feature/export/ExportHandler";
import CursorGridReadout from "./CursorGridReadout";
import DraftPointMarkers, { plainDraftPositions } from "./DraftPointMarkers";
import MsnxRouteLayer, {
  buildIcon as buildSketchPointIcon,
} from "../feature/msnxImport/MsnxRouteLayer";
import LocalPointsLayer from "../feature/localPoints/LocalPointsLayer";
import ThreatLayer from "../feature/threats/ThreatLayer";
import { getMapStyle } from "../feature/mapStyles/mapStyles";
import { NO_CHARTS } from "../feature/vfrCharts/useVfrCharts";
import { VFR_STYLE_ID } from "../feature/vfrCharts/vfrCharts";
import VfrAttribution from "../feature/vfrCharts/VfrAttribution";
import VfrChartLayers from "../feature/vfrCharts/VfrChartLayers";
import KmzOverlayLayer from "../feature/overlays/KmzOverlayLayer";
import MapLayerTiles from "../feature/mapLayers/MapLayerTiles";
import MgrsGridLayer from "../feature/mgrsGrid/MgrsGridLayer";
import SlopeLayer from "../feature/terrain/SlopeLayer";
import { SLOPE_OPACITY } from "../feature/terrain/slopeOpacity";
import PresenceLayer from "../feature/missionPacks/ui/PresenceLayer";
import SandtableLayer from "../feature/brief/SandtableLayer";
import StartAtLocation from "../feature/startLocation/StartAtLocation";
import MapTap from "../feature/phoneFrame/MapTap";
import GraphicScale from "../feature/graphicScale/GraphicScale";
import RouteDoghouseLayer from "../feature/routeDoghouses/RouteDoghouseLayer";
import RouteTickLayer from "../feature/routeTicks/RouteTickLayer";

// Fix for default Leaflet marker icons in React
delete L.Icon.Default.prototype._getIconUrl;
L.Icon.Default.mergeOptions({
  iconRetinaUrl: markerIcon2x,
  iconUrl: markerIcon,
  shadowUrl: markerShadow,
});

// Custom Icons
const starIcon = new L.Icon({
  iconUrl: "/icons/Gold_Star.svg",
  iconSize: [15, 15],
});

// Zoom only when the user selects a new LZ/PZ target. `targetLocation` is
// derived from workspace state and is recreated on normal renders, so using
// the array itself as an effect dependency would otherwise lock the map back
// to zoom 17 after every analysis or graphic edit. While a brief is presented
// (`paused`) the sandtable moves the map: a target that changes meanwhile (in a
// pack, someone else's) is noted, not flown to, then or after.
function MapUpdater({ center, targetId, paused = false, zoom = 17 }) {
  const map = useMap();
  const lastTargetKeyRef = useRef(null);
  const latitude = center?.[0];
  const longitude = center?.[1];

  useEffect(() => {
    if (!Number.isFinite(latitude) || !Number.isFinite(longitude)) return;

    const targetKey = `${targetId ?? "target"}:${latitude.toFixed(7)},${longitude.toFixed(7)}`;
    if (lastTargetKeyRef.current === targetKey) return;

    lastTargetKeyRef.current = targetKey;
    if (!paused) map.setView([latitude, longitude], zoom);
  }, [latitude, longitude, map, targetId, paused, zoom]);

  return null;
}

// Leaflet only notices the window being resized, not its own box: the sidebar folding and the dock
// opening or closing change the map's size, so watch the container and tell Leaflet.
function SizeWatcher() {
  const map = useMap();
  useEffect(() => {
    if (typeof ResizeObserver === "undefined") return undefined;
    const observer = new ResizeObserver(() => map.invalidateSize({ pan: false }));
    observer.observe(map.getContainer());
    return () => observer.disconnect();
  }, [map]);
  return null;
}

function MapInteractionHandler({
  isDrawingLZ,
  setDrawingPoints,
  handleMapRightClick,
  setContextMenu,
  isSketchingRoute,
  addDraftPoint,
  onDraftPointContextMenu,
  isDrawingBackstop,
  addBackstopDraftPoint,
  isDrawingFlot,
  addFlotDraftPoint,
  isDrawingPhaseLine,
  addPhaseLineDraftPoint,
  onMapMove,
  presenting = false,
}) {
  const map = useMapEvents({
    moveend: () => {
      if (onMapMove) {
        const c = map.getCenter();
        onMapMove([c.lat, c.lng]);
      }
    },
    contextmenu: (e) => {
      // A brief being presented takes no edits: no menu, and not the browser's either.
      if (presenting) {
        e.originalEvent.preventDefault();
        return;
      }
      if (isDrawingLZ) return; // Don't interrupt drawing
      if (isDrawingBackstop || isDrawingFlot || isDrawingPhaseLine) {
        e.originalEvent.preventDefault();
        return;
      }
      if (isSketchingRoute) {
        // Right-click while drawing a route: designate a point (target / IP /
        // checkpoint) at this location instead of the normal map menu.
        e.originalEvent.preventDefault();
        onDraftPointContextMenu(
          e.latlng.lat,
          e.latlng.lng,
          e.originalEvent.clientX,
          e.originalEvent.clientY,
        );
        return;
      }
      // Stop the default browser right-click menu
      e.originalEvent.preventDefault();
      handleMapRightClick(
        e.latlng.lat,
        e.latlng.lng,
        e.originalEvent.clientX,
        e.originalEvent.clientY,
      );
    },
    click: (e) => {
      if (presenting) return;
      if (isDrawingLZ) {
        setDrawingPoints((prev) => [...prev, [e.latlng.lat, e.latlng.lng]]);
      } else if (isSketchingRoute) {
        addDraftPoint(e.latlng.lat, e.latlng.lng);
      } else if (isDrawingBackstop) {
        addBackstopDraftPoint(e.latlng.lat, e.latlng.lng);
      } else if (isDrawingFlot) {
        addFlotDraftPoint(e.latlng.lat, e.latlng.lng);
      } else if (isDrawingPhaseLine) {
        addPhaseLineDraftPoint(e.latlng.lat, e.latlng.lng);
      } else {
        setContextMenu(null); // Click anywhere else to close the menu
      }
    },
  });
  return null;
}

const MapView = ({
  importedRoutes,
  onUpdateMsnxPointPosition,
  onInsertMsnxPoint,
  sketchedRoutes,
  onUpdateSketchPointPosition,
  onSketchPointContextMenu,
  isSketchingRoute,
  addDraftPoint,
  onDraftPointContextMenu,
  draftPoints,
  activeDiagramId,
  targetLocation,
  // Where something other than a target asks the map to go ({ lat, lon, key }: a grid link): flown to once per key.
  flyTo = null,
  mapData,
  detectedLZ,
  lzMeasurements,
  onLzMeasureChange,
  assets,
  aircraftProfiles,
  activeAircraftProfile,
  updateAsset,
  deleteAsset,
  terrainData,
  showHeatmap,
  doghouses,
  updateDoghouse,
  goArounds,
  updateGoAround,
  deleteGoAround,
  backstops = [],
  updateBackstop,
  onBackstopContextMenu,
  isDrawingBackstop = false,
  backstopDraftPoints = [],
  addBackstopDraftPoint,
  flots = [],
  updateFlot,
  onFlotContextMenu,
  isDrawingFlot = false,
  flotDraftPoints = [],
  addFlotDraftPoint,
  phaseLines = [],
  updatePhaseLine,
  onPhaseLineContextMenu,
  isDrawingPhaseLine = false,
  phaseLineDraftPoints = [],
  addPhaseLineDraftPoint,
  pzMarkers,
  updatePZMarker,
  deletePZMarker,
  units,
  updateUnitPosition,
  deleteUnit,
  onEditUnit,
  showLZOutline,
  sectors,
  updateSectorPoint,
  moveSector,
  deleteSector,
  exportBox,
  updateExportBox,
  deleteExportBox,
  isExporting,
  onExportComplete,
  setExportProgress,
  setIsExporting,
  setExportBox,
  isDrawingLZ,
  drawingPoints,
  setDrawingPoints,
  customLZ,
  handleMapRightClick,
  handleLZRightClick,
  setContextMenu,
  mapStyle,
  showMgrsGrid,
  showRouteDoghouses = true,
  // Tick marks along the routes every interval of flight, and the interval in seconds: this browser's (useRouteTicks).
  showRouteTicks = true,
  routeTickInterval,
  mapOverlays = [],
  overlayFit = null,
  // The imported map layers switched on (feature/mapLayers): { drawn, links, base, fit, tileFailed } of useMapLayers.
  importedLayers = null,
  // The slope map's opacity, a percentage of its own: this browser's (slopeOpacity.js).
  slopeOpacity = SLOPE_OPACITY.DEFAULT,
  localPointSets,
  onAddLocalPointToRoute,
  threats,
  onThreatMove,
  onThreatEdit,
  onMapMove,
  presence,
  onPoint,
  // The live sandtable (feature/brief): while it is given, the map shows the brief's step and nothing of the planning
  // layers, and takes no edit. They are drawn again, as they were, when it ends.
  presentation = null,
  // The open LZ/PZ's own layers (its target, boundary, slope map and planning graphics). The mission overlay's dialog
  // takes them off while it is open: the overlay is the routes, control measures, threats and points, never an LZ/PZ,
  // and the map behind the dialog then shows what goes in (feature/missionOverlay).
  lzShown = true,
  vfrCharts = NO_CHARTS,
  // Given the Leaflet map once it is made: the zoom buttons beside the map work it (feature/mapZoom), and a phone's
  // Set Target reads its middle.
  onMap,
  // A phone's frame (usePhoneFrame): told of a single tap on the map, which hides it and shows it again.
  frameTap = null,
}) => {
  // Default Center (somewhere neutral)
  const defaultCenter = [34.0522, -118.2437];
  // A FLOT or a phase line being drawn takes the map's clicks, as a route's sketch does.
  const isDrawingLine = isDrawingFlot || isDrawingPhaseLine;
  const activeMapStyle = getMapStyle(mapStyle);
  // Visible local points that a dragged route point can snap onto. Memoized so
  // the route layers aren't handed a fresh array on every unrelated re-render.
  const routesForDoghouses = useMemo(
    () => [...(importedRoutes || []), ...(sketchedRoutes || [])],
    [importedRoutes, sketchedRoutes],
  );
  const localSnapPoints = useMemo(
    () =>
      (localPointSets || [])
        .filter((set) => set.visible !== false)
        .flatMap((set) => set.points),
    [localPointSets],
  );
  return (
    <MapContainer
      ref={onMap}
      id="map-to-export"
      center={defaultCenter}
      zoom={11}
      // The app's own zoom buttons stand beside the map (feature/mapZoom), in place of Leaflet's.
      zoomControl={false}
      style={{ height: "100%", width: "100%" }}
      preserveDrawingBuffer={true}
      preferCanvas={true}
      // Fractional zoom keeps a trackpad pinch or swipe smooth. With a 0.1 snap Leaflet no
      // longer rounds a wheel notch up to a whole level, so the wheel rate is set here: 30 px
      // per level gives about one level per mouse notch on Windows Chrome at 100–150% display
      // scaling (Leaflet divides each notch by 2 × devicePixelRatio there). At 120, a notch was
      // 0.2–0.3 of a level and the +/− buttons 0.1, which made a laptop slow to zoom and pan.
      zoomSnap={0.1}
      zoomDelta={1}
      wheelPxPerZoomLevel={30}
      updateWhenZooming={false}
    >
      {/* First, so it hears every later move: the person's location, asked once, used only while nothing else set the view */}
      <StartAtLocation claimed={Boolean(targetLocation || flyTo || presentation)} />

      {/* Base Layer - driven by the mapStyles registry */}
      {activeMapStyle.id === VFR_STYLE_ID ? (
        <>
          <VfrChartLayers charts={vfrCharts} />
          <VfrAttribution charts={vfrCharts} />
        </>
      ) : (
        <TileLayer
          key={activeMapStyle.id} // Forces Leaflet to refresh when the style changes
          url={activeMapStyle.url}
          crossOrigin="anonymous"
          {...activeMapStyle.options}
        />
      )}

      {/* The imported map layers switched on: over the base map, under the KMZ overlays and everything else */}
      {importedLayers && (
        <MapLayerTiles
          layers={importedLayers.drawn}
          links={importedLayers.links}
          base={importedLayers.base}
          fit={importedLayers.fit}
          onExpired={importedLayers.tileFailed}
        />
      )}

      {/* The KMZ and KML overlays that are switched on, under the grid and everything planned */}
      <KmzOverlayLayer
        overlays={mapOverlays}
        fit={overlayFit}
        passive={Boolean(presentation) || isDrawingLZ || isDrawingLine || isDrawingBackstop || isSketchingRoute}
      />

      {/* The MGRS grid, over any base map; screen only, never on an LZ card */}
      {showMgrsGrid && <MgrsGridLayer />}

      <MapInteractionHandler
        isDrawingLZ={isDrawingLZ}
        setDrawingPoints={setDrawingPoints}
        handleMapRightClick={handleMapRightClick}
        setContextMenu={setContextMenu}
        isSketchingRoute={isSketchingRoute}
        isDrawingBackstop={isDrawingBackstop}
        addBackstopDraftPoint={addBackstopDraftPoint}
        isDrawingFlot={isDrawingFlot}
        addFlotDraftPoint={addFlotDraftPoint}
        isDrawingPhaseLine={isDrawingPhaseLine}
        addPhaseLineDraftPoint={addPhaseLineDraftPoint}
        addDraftPoint={addDraftPoint}
        onDraftPointContextMenu={onDraftPointContextMenu}
        onMapMove={onMapMove}
        presenting={Boolean(presentation)}
      />
      {frameTap && <MapTap before={frameTap.beforeTap} onTap={frameTap.onTap} />}

      {presentation && <SandtableLayer presentation={presentation} />}

      {!presentation && (<>
        {/* In-progress route sketch */}
        {isSketchingRoute && draftPoints.length > 0 && (
          <>
            <Polyline
              positions={draftPoints.map((p) => [p.lat, p.lon])}
              pathOptions={{ color: "#64D2FF", weight: 3, dashArray: "5, 5" }}
            />
            <DraftPointMarkers positions={plainDraftPositions(draftPoints)} color="#64D2FF" />
            {draftPoints.map(
              (p, i) =>
                p.designation && (
                  <Marker
                    key={`draft-${i}`}
                    position={[p.lat, p.lon]}
                    icon={buildSketchPointIcon(
                      { kind: "amps", ptType: p.designation.ptType },
                      "#64D2FF",
                    )}
                  >
                    <Tooltip permanent direction="top" offset={[0, -12]}>
                      {(p.designation.name || "").replace(/^\./, "")}
                    </Tooltip>
                  </Marker>
                ),
            )}
          </>
        )}

        {lzShown && isDrawingBackstop && backstopDraftPoints.length > 0 && (
          <>
            <Polyline positions={backstopDraftPoints.map((p) => [p.lat, p.lon])} pathOptions={BACKSTOP_CASING} />
            <Polyline positions={backstopDraftPoints.map((p) => [p.lat, p.lon])} pathOptions={BACKSTOP_LINE} />
            {backstopDraftPoints.map((p, i) => (
              <CircleMarker key={`backstop-draft-${i}`} center={[p.lat, p.lon]} radius={4} pathOptions={{ color: "#ffffff", weight: 2, fillColor: BACKSTOP_RED, fillOpacity: 1 }} interactive={false} />
            ))}
          </>
        )}

        {isDrawingFlot && flotDraftPoints.length > 0 && (
          <>
            <Polyline positions={flotDraftPoints.map((p) => [p.lat, p.lon])} pathOptions={{ color: "#2f8fff", weight: 3, dashArray: "8 6" }} />
            {flotDraftPoints.map((p, i) => (
              <CircleMarker key={`flot-draft-${i}`} center={[p.lat, p.lon]} radius={4} pathOptions={{ color: "#ffffff", weight: 2, fillColor: "#2f8fff", fillOpacity: 1 }} interactive={false} />
            ))}
          </>
        )}

        {flots.map((flot) => (
          <Flot
            key={`flot-${flot.id}`}
            data={flot}
            onChange={updateFlot}
            onContextMenu={onFlotContextMenu}
            passive={isDrawingLine || isDrawingBackstop || isDrawingLZ || isSketchingRoute}
          />
        ))}

        {isDrawingPhaseLine && phaseLineDraftPoints.length > 0 && (
          <>
            <Polyline positions={phaseLineDraftPoints.map((p) => [p.lat, p.lon])} pathOptions={{ color: PHASE_LINE_CASING, weight: 6, opacity: 0.85 }} />
            <Polyline positions={phaseLineDraftPoints.map((p) => [p.lat, p.lon])} pathOptions={{ color: PHASE_LINE_COLOR, weight: 3, dashArray: "8 6" }} />
            {phaseLineDraftPoints.map((p, i) => (
              <CircleMarker key={`phase-line-draft-${i}`} center={[p.lat, p.lon]} radius={4} pathOptions={{ color: PHASE_LINE_CASING, weight: 2, fillColor: PHASE_LINE_COLOR, fillOpacity: 1 }} interactive={false} />
            ))}
          </>
        )}

        {phaseLines.map((line) => (
          <PhaseLine
            key={`phase-line-${line.id}`}
            data={line}
            onChange={updatePhaseLine}
            onContextMenu={onPhaseLineContextMenu}
            passive={isDrawingLine || isDrawingBackstop || isDrawingLZ || isSketchingRoute}
          />
        ))}

        {/* Render the Active Drawing Line */}
        {lzShown && isDrawingLZ && drawingPoints.length > 0 && (
          <>
            <Polyline
              positions={drawingPoints}
              pathOptions={{ color: "#FFC107", weight: 3, dashArray: "5, 5" }}
            />
            <DraftPointMarkers positions={drawingPoints} color="#FFC107" />
          </>
        )}

        {/* Render the Completed Custom Polygon */}
        {lzShown && customLZ && (
          <Polygon
            positions={customLZ}
            pathOptions={{
              color: "#FFC107",
              weight: 3,
              fillColor: "#FFC107",
              fillOpacity: 0.2,
            }}
            eventHandlers={{
              contextmenu: (e) => {
                L.DomEvent.stop(e); // Prevent the map from seeing this right-click
                e.originalEvent.preventDefault();

                handleLZRightClick(
                  e.latlng.lat,
                  e.latlng.lng,
                  e.originalEvent.clientX,
                  e.originalEvent.clientY,
                );
              },
            }}
          />
        )}
      </>)}

      {/* Logic to Zoom when target changes */}
      <MapUpdater center={targetLocation} targetId={activeDiagramId} paused={Boolean(presentation)} />
      {flyTo && <MapUpdater center={[flyTo.lat, flyTo.lon]} targetId={`fly:${flyTo.key}`} zoom={flyTo.zoom ?? 17} paused={Boolean(presentation)} />}
      <SizeWatcher />
      {/* The LZ/PZ's doghouses, go-arounds and units shrink as the map zooms out past the LZ's own scale */}
      <GraphicScale boundary={detectedLZ || customLZ} />

      {!presentation && (<>
        {(presence?.length > 0 || onPoint) && <PresenceLayer people={presence} onPoint={onPoint} />}

        <MsnxRouteLayer
          routes={importedRoutes}
          onUpdatePosition={onUpdateMsnxPointPosition}
          onInsertPoint={onInsertMsnxPoint}
          snapPoints={localSnapPoints}
          drawing={isDrawingLZ || isSketchingRoute || isDrawingBackstop || isDrawingLine}
        />

        <MsnxRouteLayer
          routes={sketchedRoutes}
          onUpdatePosition={onUpdateSketchPointPosition}
          onInsertPoint={onInsertMsnxPoint}
          onPointContextMenu={onSketchPointContextMenu}
          snapPoints={localSnapPoints}
          drawing={isDrawingLZ || isSketchingRoute || isDrawingBackstop || isDrawingLine}
        />

        {/* A tick every interval of flight along the routes shown, with its time; in an overlay export as on the screen */}
        <RouteTickLayer routes={routesForDoghouses} shown={showRouteTicks} interval={routeTickInterval} />

        {/* A doghouse on each leg of the routes shown, from the route's plan; in an overlay export as on the screen */}
        <RouteDoghouseLayer routes={routesForDoghouses} shown={showRouteDoghouses} />

        <LocalPointsLayer pointSets={localPointSets} onAddToRoute={onAddLocalPointToRoute} />

        <ThreatLayer threats={threats} onMove={onThreatMove} onEdit={onThreatEdit} />

        {lzShown && (<>
        {/* 1. The Grid Location (Green Star) */}
        {targetLocation && (
          <Marker position={targetLocation} icon={starIcon}>
            <Popup>{mapData.mgrs}</Popup>
          </Marker>
        )}

        {/* 2. The Auto-Detected Field (Blue Outline) */}
        {showLZOutline && detectedLZ && (
          <Polygon
            pathOptions={{
              color: "#0056b3", 
              weight: 3, 
              fillColor: "#0056b3", 
              fillOpacity: 0.1,
              dashArray: "5, 5",
            }}
            positions={detectedLZ}
          />
        )}

        {detectedLZ && (
          <LZDimensions
            key={`lz-dimensions-${activeDiagramId ?? "none"}`}
            detectedLZ={detectedLZ}
            measurements={lzMeasurements}
            onChange={onLzMeasureChange}
          />
        )}

        <SlopeLayer terrainData={terrainData} shown={showHeatmap} opacity={slopeOpacity / 100} />

        {doghouses.map((dh) => (
          <Doghouse
            key={`${activeDiagramId ?? "lz"}-doghouse-${dh.id}`}
            data={dh}
            updateDoghouse={updateDoghouse}
          />
        ))}

        {goArounds.map((ga) => (
          <GoAroundMarker
            key={`${activeDiagramId ?? "lz"}-go-around-${ga.id}`}
            data={ga}
            updateGoAround={updateGoAround}
            deleteGoAround={deleteGoAround}
          />
        ))}

        {targetLocation && backstops.map((backstop) => (
          <Backstop
            key={`${activeDiagramId ?? "lz"}-backstop-${backstop.id}`}
            data={backstop}
            target={targetLocation}
            onChange={updateBackstop}
            onContextMenu={onBackstopContextMenu}
            passive={isDrawingBackstop || isDrawingLine || isDrawingLZ || isSketchingRoute}
          />
        ))}

        {pzMarkers.map((pz) => (
          <PZMarker
            key={`${activeDiagramId ?? "lz"}-pz-${pz.id}`}
            data={pz}
            updatePZMarker={updatePZMarker}
            deletePZMarker={deletePZMarker}
          />
        ))}

        {units &&
          units.map((unit) => (
            <UnitMarker
              key={`${activeDiagramId ?? "lz"}-unit-${unit.id}`}
              data={unit}
              updateUnitPosition={updateUnitPosition}
              deleteUnit={deleteUnit}
              onEdit={onEditUnit}
            />
          ))}

        {assets.map((asset, index) => (
          <Helicopter
            key={`${activeDiagramId ?? "lz"}-helo-${asset.id}`}
            asset={asset}
            allAssets={assets}
            updateAsset={updateAsset}
            deleteAsset={deleteAsset}
            profiles={aircraftProfiles}
            activeProfile={activeAircraftProfile}
          />
        ))}

        {sectors.map((sector) => (
          <SectorMarker
            key={`${activeDiagramId ?? "lz"}-sector-${sector.id}`}
            data={sector}
            updateSectorPoint={updateSectorPoint}
            moveSector={moveSector}
            deleteSector={deleteSector}
          />
        ))}

        {/* EXPORT BOXES */}
        {!isExporting && exportBox && (
          <ExportBox
            id="red"
            bounds={exportBox}
            color="red"
            aspectRatio={663 / 555} // Freeform or fixed, up to you
            onUpdate={updateExportBox}
            onDelete={() => {
              setExportBox(null); // Removes the box from the map
              setIsExporting(false); // Kills the UI progress bar overlay
              setExportProgress(0); // Resets progress
            }}
          />
        )}
        </>)}
      </>)}

      {/* Export Logic */}
      <ExportHandler
        isExporting={isExporting}
        exportBox={exportBox}
        setExportProgress={setExportProgress}
        onExportComplete={onExportComplete}
      />

      <CursorGridReadout />
    </MapContainer>
  );
};

export default MapView;
