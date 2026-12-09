import React, { useState, useEffect, useCallback, useMemo, useRef } from "react";
import MapView from "./components/MapView";
import Controls, { diagramReadiness } from "./components/Controls";
import "./App.css";
import { convertToLatLongString } from "./utils/Helpers";
import { toMgrs } from "./utils/mgrs";
import ExportModal from "./feature/export/ExportModal";
import MobileQuickAccess from "./components/MobileQuickAccess";
import PhoneBar from "./feature/phoneFrame/PhoneBar";
import { railStage } from "./feature/phoneFrame/phoneFrame";
import usePhoneFrame from "./feature/phoneFrame/usePhoneFrame";
import useElementHeight from "./feature/phoneFrame/useElementHeight";
import MapZoom from "./feature/mapZoom/MapZoom";
import TopBarSearch from "./feature/shell/TopBarSearch";
import { searchPlaces } from "./feature/places/usePlaceSearch";
import { searchablePoints } from "./feature/localPoints/localPointSearch";
import { placeZoom } from "./feature/places/placeWords";
import SidebarCollapseToggle from "./components/SidebarCollapseToggle";
import { useIsMobile } from "./feature/auth/useIsMobile";
import api from "./feature/auth/api";
import {
  createDefaultDoghouses,
  useDoghouses,
} from "./feature/doghouses/useDoghouses";
import { useHelicopters } from "./feature/helicopters/useHelicopters";
import { useSectorsOfFire } from "./feature/sectorsOfFire/useSectorsOfFire";
import { useGoAround } from "./feature/goAround/useGoAround";
import { useBackstops } from "./feature/backstops/useBackstops";
import BackstopDrawBar from "./feature/backstops/BackstopDrawBar";
import { useFlots } from "./feature/flot/useFlots";
import { flotsFromData } from "./feature/flot/flots";
import { usePhaseLines } from "./feature/phaseLines/usePhaseLines";
import { PHASE_LINE_NAME_MAX, cleanPhaseLineName, nextPhaseLineName, phaseLinesFromData } from "./feature/phaseLines/phaseLines";
import { MEASURES, MEASURES_NAME, isMeasuresSet, isMeasuresSetId, lineCount, newMeasuresSetId, sessionSets } from "./feature/setLines/setLines";
import { useWeather } from "./feature/weather/useWeather";
import { useUnit } from "./feature/unit/useUnit";
import { usePzMarker } from "./feature/pzMarker/usePzMarker";
import { useTerrain } from "./feature/terrain/useTerrain";
import { useExport } from "./feature/export/useExport";
import useCaptureArea from "./feature/export/useCaptureArea";
import { useAuth } from "./feature/auth/AuthContext";
import { useSavedMaps } from "./feature/savedMaps/useSavedMaps";
import { useMsnxImport } from "./feature/msnxImport/useMsnxImport";
import { useAircraftProfiles } from "./feature/aircraft/useAircraftProfiles";
import AircraftProfileModal from "./feature/aircraft/AircraftProfileModal";
import { matchProfileToAircraft } from "./feature/aircraft/aircraftProfiles";
import { isOpenedSetId, useRouteSketch } from "./feature/msnxImport/useRouteSketch";
import { defaultRoutePlan } from "./feature/msnxImport/routeCalc";
import { useOverlays } from "./feature/overlays/useOverlays";
import PointDialog from "./feature/localPoints/PointDialog";
import { exportPointsGpx, exportPointsLps } from "./feature/localPoints/exportPoints";
import { newPointId } from "./feature/localPoints/customPoints";
import ForeFlightModal from "./feature/msnxImport/ForeFlightModal";
import { useSavedRoutes } from "./feature/msnxImport/useSavedRoutes";
import { exportRouteSetFiles } from "./feature/msnxImport/exportRouteSet";
import MapStyleSwitcher from "./feature/mapStyles/MapStyleSwitcher";
import useVfrCharts from "./feature/vfrCharts/useVfrCharts";
import { VFR_STYLE_ID } from "./feature/vfrCharts/vfrCharts";
import useMgrsGrid from "./feature/mgrsGrid/useMgrsGrid";
import useRouteDoghouses from "./feature/routeDoghouses/useRouteDoghouses";
import useRouteTicks from "./feature/routeTicks/useRouteTicks";
import { doghousesBesideLegs, flightDataWithLegs, lzLegs } from "./feature/routeDoghouses/lzLegs";
import useSlopeOpacity from "./feature/terrain/slopeOpacity";
import { useLocalPoints } from "./feature/localPoints/useLocalPoints";
import { useThreats } from "./feature/threats/useThreats";
import { parseThsFile } from "./feature/threats/parseThs";
import { setNameFromFile } from "./feature/threats/threatSets";
import ThreatDialog from "./feature/threats/ThreatDialog";
import ThreatExportModal from "./feature/threats/ThreatExportModal";
import MissionOverlayDialog from "./feature/missionOverlay/MissionOverlayDialog";
import StripChartsDialog from "./feature/stripExport/StripChartsDialog";
import MissionPdfDialog from "./feature/missionPdf/MissionPdfDialog";
import { routeReady } from "./feature/stripExport/stripExport";
import UnitBuilder from "./feature/unit/UnitBuilder";
import { useLzWorkspace } from "./feature/lzWorkspace/useLzWorkspace";
import { withLzMeasure } from "./feature/lzMeasure/lzMeasure";
import CopyGridTitle from "./components/CopyGridTitle";
import Icon from "./feature/ui/Icon";
import ShareGridDialog from "./feature/gridShare/ShareGridDialog";
import { captureGridLink, takeGridLink } from "./feature/gridShare/gridLinkCapture";
import Lz3DWindow from "./feature/viewer3d/Lz3DWindow";
import { releaseAbandonedBuilds } from "./feature/viewer3d/useLidarTileset";
import { useBuildOnSave } from "./feature/viewer3d/useBuildOnSave";
import TopBar from "./feature/shell/TopBar";
import Dock, { useDock } from "./feature/shell/Dock";
import LzPanel, { diagramTitle } from "./feature/shell/LzPanel";
import RoutesDockPanel from "./feature/shell/RoutesDockPanel";
import ThreatsDockPanel from "./feature/shell/ThreatsDockPanel";
import LibraryDialog from "./feature/library/LibraryDialog";
import useLzSaves from "./feature/saveDialog/useLzSaves";
import useRouteSaves, { SKETCHES } from "./feature/saveDialog/useRouteSaves";
import NameDialog from "./feature/ui/NameDialog";
import { useToast } from "./feature/ui/Toast";
import { nextStepSeq } from "./feature/undo/history";
import { useUndo } from "./feature/undo/useUndo";
import { whyPointStays } from "./feature/msnxImport/sketchOps";
import useApiCompat from "./feature/apiCompat/useApiCompat";
import useFilePicker from "./feature/imports/useFilePicker";
import useImports, { movePointsToPack } from "./feature/imports/useImports";
import useDocuments from "./feature/documents/useDocuments";
import { acceptFor, hasOriginal, originalTitle, typeOf } from "./feature/documents/documentWords";
import { getDocumentOriginal, getDocumentPdf } from "./feature/documents/documentsApi";
import ImportsPanel from "./feature/imports/ImportsPanel";
import { useMapLayerLibrary, useMapLayers } from "./feature/mapLayers/useMapLayers";
import { libraryLayerKey, packLayerKey } from "./feature/mapLayers/mapLayers";
import MapLayerUploads from "./feature/mapLayers/MapLayerUploads";
import { setSummary } from "./feature/saveDialog/useRouteSaves";
import { ConfirmDialog } from "./feature/ui/Dialog";
import { useMenu } from "./feature/ui/Menu";
import { PanelHead } from "./feature/shell/Dock";
import usePackWorkspace from "./feature/missionPacks/ui/usePackWorkspace";
import { useBrief } from "./feature/brief/useBrief";
import BriefMenu from "./feature/brief/BriefMenu";
import BriefSetup from "./feature/brief/BriefSetup";
import { SandtableBar, SandtableStage, SandtableSteps, useSandtable } from "./feature/brief/Sandtable";
import PackPanel from "./feature/missionPacks/ui/PackPanel";
import WorkspaceSwitcher from "./feature/missionPacks/ui/WorkspaceSwitcher";
import { FinishedBanner } from "./feature/missionPacks/ui/PackDialogs";
import { lzDiagramFromItem, packDiagramId } from "./feature/missionPacks/packLz";
import { packLocalRef } from "./feature/missionPacks/packRef";
import SurveyBook from "./feature/surveys/SurveyBook";

const resolveStateUpdate = (nextValue, currentValue) =>
  typeof nextValue === "function" ? nextValue(currentValue) : nextValue;

// The desktop control panel toggles between its full width and a narrow icon
// rail, wide enough for the tool icons. The search is the top bar's.
const SIDEBAR_RAIL = 76;
const SIDEBAR_DEFAULT = 320;
const SIDEBAR_COLLAPSED_KEY = "avtac.sidebarCollapsed";

// One list for "no threats", so the brief is not compiled again at every render with the threats feature off.
const NO_THREATS = Object.freeze([]);

// While a brief is presented a file dropped on the map is neither imported (nothing changes the plan) nor opened by
// the browser in the app's place.
const IGNORE_DROPS = {
  onDragOver: (event) => {
    event.preventDefault();
    if (event.dataTransfer) event.dataTransfer.dropEffect = "none";
  },
  onDrop: (event) => event.preventDefault(),
};

const DRAWING_ALREADY = "Finish or cancel what you are drawing on the map first.";

const EMPTY_LZ_GRAPHICS = Object.freeze({
  doghouses: Object.freeze([]),
  helicopters: Object.freeze([]),
  pzMarkers: Object.freeze([]),
  sectorsOfFire: Object.freeze([]),
  goArounds: Object.freeze([]),
  units: Object.freeze([]),
  measurements: Object.freeze([]),
  exportBox: null,
});

function App() {
  const [contextMenu, setContextMenu] = useState(null);
  const [loading, setLoading] = useState(false);
  const [isMobileMenuOpen, setIsMobileMenuOpen] = useState(false);
  // Empty until a target is set, so the search says what it takes.
  const [gridInput, setGridInput] = useState("");
  const [isDrawingLZ, setIsDrawingLZ] = useState(false);
  const [drawingPoints, setDrawingPoints] = useState([]);
  const boundaryVisit = useRef(null);
  const [clickedGrid, setClickedGrid] = useState("Loading...");
  const [mapStyle, setMapStyle] = useState("satellite");
  const vfrCharts = useVfrCharts(mapStyle === VFR_STYLE_ID);
  // The MGRS grid over the map: this browser's preference, not the diagram's (unlike mapStyle).
  const { showMgrsGrid, setShowMgrsGrid } = useMgrsGrid();
  // A doghouse on each leg of the routes shown: this browser's preference too, on until turned off.
  const { showRouteDoghouses, setShowRouteDoghouses } = useRouteDoghouses();
  // Tick marks along the routes shown every interval of flight, and the interval: this browser's preference too.
  const { showRouteTicks, setShowRouteTicks, routeTickInterval, setRouteTickInterval } = useRouteTicks();
  // How opaque the slope map is drawn: this browser's too.
  const { slopeOpacity, setSlopeOpacity } = useSlopeOpacity();

  // Resizable/collapsible desktop control panel. Width persists across sessions;
  // below the compact threshold the panel renders as an icon rail. On mobile the
  // sidebar is a full-screen overlay, so width/compact don't apply there.
  const isMobile = useIsMobile();
  const [sidebarCollapsed, setSidebarCollapsed] = useState(
    () => localStorage.getItem(SIDEBAR_COLLAPSED_KEY) === "1",
  );
  useEffect(() => {
    localStorage.setItem(SIDEBAR_COLLAPSED_KEY, sidebarCollapsed ? "1" : "0");
  }, [sidebarCollapsed]);
  const sidebarCompact = !isMobile && sidebarCollapsed;
  const sidebarWidth = sidebarCollapsed ? SIDEBAR_RAIL : SIDEBAR_DEFAULT;

  const lzWorkspace = useLzWorkspace();
  const {
    activeDiagram,
    activeDiagramId,
    diagrams,
    hasActiveTarget,
    canAnalyze,
    canEditGraphics,
    startDiagram,
    setActiveDiagram,
    setAnalysisDraft,
    setRuntimeTerrainData,
    completeAnalysis,
    resetAnalysis,
    setGraphicCollection,
    setGraphics,
    setFlightData: setDiagramFlightData,
    setView,
    markSaved,
    markDirty,
    clearSaved,
    removeDiagram,
    importLegacySnapshot,
  } = lzWorkspace;
  const workspaceRef = useRef(lzWorkspace.workspace);
  const { show: toast } = useToast();
  // Which of the server's optional services are up (/api/config): Office files are offered only where it converts them.
  const { services } = useApiCompat();
  const dock = useDock("lz");

  useEffect(() => {
    workspaceRef.current = lzWorkspace.workspace;
  }, [lzWorkspace.workspace]);

  const targetLocation = activeDiagram?.target
    ? [activeDiagram.target.lat, activeDiagram.target.lon]
    : null;
  const detectedLZ = activeDiagram?.analysis?.detectedLZ ?? null;
  const customLZ = activeDiagram?.analysis?.customLZ ?? null;
  const terrainData = activeDiagram?.analysis?.terrainData ?? null;
  const gridElevation = activeDiagram?.analysis?.gridElevation ?? "";
  const latLong = activeDiagram?.analysis?.latLong ?? "";
  const flightData = activeDiagram?.flightData ?? {};
  const mapData = activeDiagram?.mapData ?? { mgrs: gridInput };
  const showHeatmap = activeDiagram?.view?.showHeatmap ?? false;
  const showLZOutline = activeDiagram?.view?.showLZOutline ?? true;
  const diagramStatus = activeDiagram?.status ?? "no_target";

  const updateActiveAnalysis = useCallback(
    (key, nextValue, step = null) => {
      const diagram = workspaceRef.current?.diagramsById?.[
        workspaceRef.current?.activeDiagramId
      ];
      if (!diagram?.target) return;
      setAnalysisDraft(
        {
          [key]: resolveStateUpdate(nextValue, diagram.analysis?.[key]),
        },
        diagram.id,
        step,
      );
    },
    [setAnalysisDraft],
  );

  const setCustomLZ = useCallback(
    (nextValue) => updateActiveAnalysis("customLZ", nextValue),
    [updateActiveAnalysis],
  );
  // The boundary a person draws or deletes, which undo can take back (setCustomLZ is the analysis's own).
  const setDrawnLZ = useCallback(
    (nextValue, step) => updateActiveAnalysis("customLZ", nextValue, step ?? {}),
    [updateActiveAnalysis],
  );
  const setDetectedLZ = useCallback(
    (nextValue) => updateActiveAnalysis("detectedLZ", nextValue),
    [updateActiveAnalysis],
  );
  const setGridElevation = useCallback(
    (nextValue) => updateActiveAnalysis("gridElevation", nextValue),
    [updateActiveAnalysis],
  );
  const setLatLong = useCallback(
    (nextValue) => updateActiveAnalysis("latLong", nextValue),
    [updateActiveAnalysis],
  );
  const setFlightData = useCallback(
    (nextValue) => {
      const diagram = workspaceRef.current?.diagramsById?.[
        workspaceRef.current?.activeDiagramId
      ];
      if (!diagram) return;
      setDiagramFlightData(
        resolveStateUpdate(nextValue, diagram.flightData ?? {}),
        diagram.id,
      );
    },
    [setDiagramFlightData],
  );

  const setActiveGraphicCollection = useCallback(
    (collection, nextValue) => {
      const diagram = workspaceRef.current?.diagramsById?.[
        workspaceRef.current?.activeDiagramId
      ];
      if (!diagram) return;
      setGraphicCollection(
        collection,
        resolveStateUpdate(nextValue, diagram.graphics?.[collection] ?? []),
        diagram.id,
      );
    },
    [setGraphicCollection],
  );

  const setDoghouses = useCallback(
    (nextValue) => setActiveGraphicCollection("doghouses", nextValue),
    [setActiveGraphicCollection],
  );
  const setHelicopters = useCallback(
    (nextValue) => setActiveGraphicCollection("helicopters", nextValue),
    [setActiveGraphicCollection],
  );
  const setPzMarkers = useCallback(
    (nextValue) => setActiveGraphicCollection("pzMarkers", nextValue),
    [setActiveGraphicCollection],
  );
  const setSectors = useCallback(
    (nextValue) => setActiveGraphicCollection("sectorsOfFire", nextValue),
    [setActiveGraphicCollection],
  );
  const setGoAround = useCallback(
    (nextValue) => setActiveGraphicCollection("goArounds", nextValue),
    [setActiveGraphicCollection],
  );
  const setUnits = useCallback(
    (nextValue) => setActiveGraphicCollection("units", nextValue),
    [setActiveGraphicCollection],
  );
  const setBackstops = useCallback(
    (nextValue) => setActiveGraphicCollection("backstops", nextValue),
    [setActiveGraphicCollection],
  );
  const setExportBox = useCallback(
    (nextValue) => {
      const diagram = workspaceRef.current?.diagramsById?.[
        workspaceRef.current?.activeDiagramId
      ];
      if (!diagram) return;
      setGraphics(
        {
          exportBox: resolveStateUpdate(
            nextValue,
            diagram.graphics?.exportBox ?? null,
          ),
        },
        diagram.id,
      );
    },
    [setGraphics],
  );
  const setShowHeatmap = useCallback(
    (nextValue) => {
      const diagram = workspaceRef.current?.diagramsById?.[
        workspaceRef.current?.activeDiagramId
      ];
      if (!diagram) return;
      setView(
        {
          showHeatmap: resolveStateUpdate(
            nextValue,
            diagram.view?.showHeatmap ?? false,
          ),
        },
        diagram.id,
      );
    },
    [setView],
  );
  const setShowLZOutline = useCallback(
    (nextValue) => {
      const diagram = workspaceRef.current?.diagramsById?.[
        workspaceRef.current?.activeDiagramId
      ];
      if (!diagram) return;
      setView(
        {
          showLZOutline: resolveStateUpdate(
            nextValue,
            diagram.view?.showLZOutline ?? true,
          ),
        },
        diagram.id,
      );
    },
    [setView],
  );

  const activeGraphics = activeDiagram?.graphics ?? EMPTY_LZ_GRAPHICS;
  // The LZ's measurement line, turned or moved on the map, is saved with the diagram like any graphic.
  const setLzMeasure = useCallback(
    (line) => setActiveGraphicCollection("measurements", (measurements) => withLzMeasure(measurements, line)),
    [setActiveGraphicCollection],
  );
  const { goAround, addGoAround, updateGoAround, deleteGoAround } =
    useGoAround(targetLocation, {
      goAround: activeGraphics.goArounds ?? [],
      setGoAround,
    });
  const backstopTools = useBackstops({ backstops: activeGraphics.backstops, setBackstops });
  const {
    sectorsOfFire,
    addSectorOfFire,
    updateSectorOfFirePoint,
    moveSectorOfFire,
    deleteSectorOfFire,
  } = useSectorsOfFire(targetLocation, {
    sectorsOfFire: activeGraphics.sectorsOfFire ?? [],
    setSectors,
  });
  const { units, addUnit, updateUnit, updateUnitPosition, deleteUnit } =
    useUnit(targetLocation, {
      units: activeGraphics.units ?? [],
      setUnits,
    });
  const [editingUnit, setEditingUnit] = useState(null);
  const { pzMarker, addPZMarker, updatePZMarker, deletePZMarker } =
    usePzMarker(targetLocation, {
      pzMarker: activeGraphics.pzMarkers ?? [],
      setPzMarkers,
    });
  const { winds, activeNotams, setActiveNotams, loadingWeather, fetchWeather, ensureWeather } =
    useWeather();
  // The weather tiles, and the wind the slope tile reduces its limits for, are the analysed LZ/PZ on the map's: opening another (or the page
  // loading with one) fetches its own. Analysing fetches it too, and a request already made for the place is not made again.
  const weatherLat = diagramStatus === "analyzed" ? activeDiagram?.target?.lat : undefined;
  const weatherLon = diagramStatus === "analyzed" ? activeDiagram?.target?.lon : undefined;
  useEffect(() => {
    if (Number.isFinite(weatherLat) && Number.isFinite(weatherLon)) ensureWeather(weatherLat, weatherLon);
  }, [weatherLat, weatherLon, ensureWeather]);
  // Aircraft profiles drive map icons, separation alerts, LZ capacity, and
  // route-planning defaults. Declared before the consumers below.
  const {
    profiles: aircraftProfiles,
    masterProfiles,
    customProfiles,
    activeProfile,
    selectProfile,
    createProfile,
    updateProfile,
    deleteProfile,
  } = useAircraftProfiles();
  const [isAircraftModalOpen, setIsAircraftModalOpen] = useState(false);
  // 3D point cloud for the active LZ/PZ. Opens over the map rather than
  // replacing it, so the 2D diagram stays available alongside.
  const [is3DOpen, setIs3DOpen] = useState(false);
  // A refresh cannot tell the build service it is leaving, so the reloaded
  // page does: point-cloud builds the previous load was waiting on are
  // released rather than left to run ahead of everything opened next.
  useEffect(() => {
    releaseAbandonedBuilds();
  }, []);
  // Saved LZs get their point cloud built in the background, ready for 3D.
  useBuildOnSave(diagrams);
  const { doghouses, updateDoghouse } = useDoghouses(targetLocation, setFlightData, {
    doghouses: activeGraphics.doghouses ?? [],
    setDoghouses,
    diagramId: activeDiagramId,
  });
  const {
    helicopters,
    addHelo,
    updateHelicopter,
    deleteHelicopter,
    proximityAlerts,
  } = useHelicopters(targetLocation, {
    helicopters: activeGraphics.helicopters ?? [],
    setHelicopters,
    profiles: aircraftProfiles,
    activeProfile,
  });

  const handleTerrainData = useCallback(
    (nextTerrainData, diagramId) => {
      const diagram = workspaceRef.current?.diagramsById?.[diagramId];
      if (!diagram?.target) return;
      setRuntimeTerrainData(nextTerrainData, diagramId);
    },
    [setRuntimeTerrainData],
  );

  const handleAnalysisComplete = useCallback(
    (analysis, diagramId) => {
      const diagram = workspaceRef.current?.diagramsById?.[diagramId];
      if (!diagram?.target) return;

      completeAnalysis(analysis, diagramId);

      // Defaults belong to this diagram alone and are created once, after
      // analysis has established the LZ/PZ. They are never regenerated when a
      // later target starts a separate diagram.
      if (!diagram.graphics?.doghouses?.length) {
        setGraphicCollection(
          "doghouses",
          createDefaultDoghouses(
            [diagram.target.lat, diagram.target.lon],
            diagramId,
          ),
          diagramId,
          { quiet: true },
        );
      }
    },
    [completeAnalysis, setGraphicCollection],
  );
  const {
    performTerrainAnalysis,
  } = useTerrain(
    targetLocation,
    setLoading,
    customLZ,
    setContextMenu,
    setLatLong,
    gridElevation,
    setGridElevation,
    detectedLZ,
    setDetectedLZ,
    setCustomLZ,
    fetchWeather,
    {
      analysisDiagramId: activeDiagramId,
      terrainData,
      onAnalysisComplete: handleAnalysisComplete,
      onTerrainData: handleTerrainData,
    },
  );

  const { user, logout } = useAuth();
  // Per-user feature entitlements from /auth/me. A missing map or key defaults
  // to enabled, so nothing is hidden while loading or for unrestricted users.
  const uf = user?.features || null;
  const feat = {
    lz_pz_tools: !uf || uf.lz_pz_tools !== false,
    routes: !uf || uf.routes !== false,
    msnx_import: !uf || uf.msnx_import !== false,
    threats: !uf || uf.threats !== false,
    cloud_save: !uf || uf.cloud_save !== false,
    exports: !uf || uf.exports !== false,
    aircraft_profiles: !uf || uf.aircraft_profiles !== false,
    // Default off (entitlements.DEFAULT_OFF): only an explicit "on" shows Mission Packs.
    mission_packs: Boolean(uf && uf.mission_packs === true),
    mission_brief: Boolean(uf && uf.mission_brief === true),
    // The LZ survey books' key: readers and the team editors (site admins always have it).
    lz_surveys: Boolean(uf && uf.lz_surveys === true),
    // Airports, heliports, navaids and fixes in the map's search (docs/PLACE_SEARCH.md).
    place_search: Boolean(uf && uf.place_search === true),
    // Documents (docs/DOCUMENTS.md): the papers of a mission, read as PDFs in the Library and in packs.
    documents: Boolean(uf && uf.documents === true),
    // Imported map layers (docs/MAP_LAYERS.md): MBTiles, GeoTIFFs and georeferenced PDFs, made into tiles by the server.
    map_layers: Boolean(uf && uf.map_layers === true),
  };
  const { history, isLoadingHistory, historyError, fetchHistory, saveMap, loadMap, updateMap, deleteMap } =
    useSavedMaps();
  // The Library dialog: null when closed, else the tab it opens on.
  const [libraryTab, setLibraryTab] = useState(null);
  const openLibrary = useCallback((tab = "lz") => setLibraryTab(tab), []);
  // The Library's documents, and the viewer and new-version dialog a pack's documents share (feature/documents). Office files are
  // offered until the server is known not to convert them; it says so in words if it does not.
  const documents = useDocuments({
    enabled: feat.documents && user != null,
    // A pack's documents are read by every member, the feature or not (docs/DOCUMENTS.md §9.3).
    signedIn: user != null,
    conversion: services ? Boolean(services.documentConversion) : true,
    toast,
  });
  const documentsInLibrary = feat.documents && feat.cloud_save;
  // The Library's imported map layers (feature/mapLayers); what the map draws of them, and their uploads, follow the packs below.
  const mapLayerLibrary = useMapLayerLibrary({ enabled: feat.map_layers && user != null });
  const mapLayersInLibrary = feat.map_layers && feat.cloud_save;
  // The top bar's workspace switcher, held here so the Library's footer can open it.
  const workspaceSwitcher = useMenu();
  const openWorkspaceSwitcher = () => {
    // On a phone its button is in the menu under the search bar, which opens first.
    phoneFrameRef.current?.openMenu();
    if (!workspaceSwitcher.open) workspaceSwitcher.toggle();
  };
  const phoneFrameRef = useRef(null);
  // One name asked for at a time (a route being finished, a route point being named).
  const [nameAsk, setNameAsk] = useState(null);
  // The point being made or changed ({ setId, group, point, at }), and the one being asked about deleting.
  const [pointAsk, setPointAsk] = useState(null);
  const [pointRemoval, setPointRemoval] = useState(null);

  const lzSaves = useLzSaves({
    getDiagram: (id) => workspaceRef.current?.diagramsById?.[id],
    diagramTitle: (diagram) => diagramTitle(diagram, workspaceRef.current?.diagramOrder?.indexOf(diagram.id) ?? 0),
    markSaved,
    markDirty,
    removeDiagram,
    library: { history, fetchHistory, saveMap, updateMap },
    signedIn: Boolean(user),
    onOpenLibrary: () => openLibrary("lz"),
  });

  const {
    importedRoutes,
    missionHistory,
    undoMission,
    redoMission,
    closeMission,
    importMsnxFile,
    updatePointPosition,
    insertPoint,
    removeRoute,
    setRouteColor,
    exportFile,
    serializeFile,
    toggleRouteVisibility,
    // Imported-route plan handlers (aliased — useRouteSketch exports the same
    // names for sketched routes).
    updateRoutePlan: updateImportedRoutePlan,
    updatePointPlanOverride: updateImportedPointOverride,
    setPointClock: setImportedPointClock,
    updatePointName: updateImportedPointName,
    refreshRouteElevations: refreshImportedElevations,
    settlePointAltitude: settleImportedPointAltitude,
    applyForecastWinds: applyImportedForecastWinds,
  } = useMsnxImport({ notify: toast });

  const importMission = async (file) => {
    const result = await importMsnxFile(file);
    // Follow the airframe the mission was actually planned for, so icons,
    // separation, and plan defaults match the file rather than whatever was
    // selected before. Unrecognised airframes leave the selection alone.
    const matched = matchProfileToAircraft(aircraftProfiles, result?.aircraft);
    if (matched) selectProfile(matched.slug);
    return result;
  };

  // What the export screen is showing: `{ route }`, or `{ set: { name, routes } }` for a whole route set.
  const [foreFlightShare, setForeFlightShare] = useState(null);

  const {
    isSketching,
    draftPoints,
    sketchedRoutes,
    sketchSets,
    sketchHistory,
    undoSketch,
    redoSketch,
    startSketch,
    cancelSketch,
    addDraftPoint,
    removeLastDraftPoint,
    finishSketch,
    designateSketchPoint,
    updateSketchPointPosition,
    insertSketchPoint,
    removeSketchPoint,
    addRoutePoint,
    appendSketchPoint,
    loadSketchRoutes,
    openSavedRoutes,
    replaceRouteSet,
    removeRouteSet,
    removeSketchRoute,
    toggleSketchVisibility,
    setSketchRouteColor,
    combineSketchRoutes,
    moveSketchRoute,
    newRouteSet,
    exportSketches,
    updateRoutePlan,
    updatePointPlanOverride,
    setSketchPointClock,
    updateSketchPointName,
    refreshRouteElevations,
    settlePointAltitude,
    applyForecastWinds,
  } = useRouteSketch({ aircraftProfile: activeProfile, notify: toast });
  const flotTools = useFlots();
  const phaseLineTools = usePhaseLines();
  // A FLOT or a phase line being drawn: a line of clicks on the map, as a route, a boundary and a backstop are.
  const drawingLine = flotTools.isDrawing || phaseLineTools.isDrawing;

  const localPoints = useLocalPoints();
  const overlayTools = useOverlays();
  const threatSets = useThreats({ userId: user?.id ?? null, canSave: feat.threats && feat.cloud_save, notify: toast });
  const {
    threats,
    editingThreat,
    beginAddThreat,
    beginEditThreat,
    cancelEdit: cancelThreatEdit,
    saveThreat,
    removeThreat,
    toggleVisibility: toggleThreatVisibility,
    moveThreat,
    importThsFile,
    exportThsFile,
    exportKmzFile,
  } = threatSets;
  // The last change to a set is written before the session ends, but a server that does not answer keeps nobody here.
  const signOut = async () => {
    await Promise.race([threatSets.flush(), new Promise((resolve) => setTimeout(resolve, 2000))]);
    logout();
  };
  const [mapCenter, setMapCenter] = useState([34.0522, -118.2437]);
  // The threat export dialog: null, or { setId } (null for every open set).
  const [showThreatExport, setShowThreatExport] = useState(null);
  // The mission overlay dialog (feature/missionOverlay).
  const [showOverlay, setShowOverlay] = useState(false);
  // The strip charts dialog (feature/stripExport).
  const [showStrips, setShowStrips] = useState(false);
  // The mission PDF dialog (feature/missionPdf).
  const [showMissionPdf, setShowMissionPdf] = useState(false);
  // The top bar's Export menu: the whole mission as one image, and every open threat in one file.
  const exportKinds = [
    feat.exports && {
      kind: "overlay",
      icon: "image",
      title: "Mission overlay",
      text: "Routes, control measures and threats as one layer · .mbtiles, .tif for ForeFlight",
    },
    feat.threats && {
      kind: "threats",
      icon: "diamond",
      title: "All threats",
      text: threats.length ? `${threats.length} in one file · .kmz, .kml for ForeFlight, ATAK` : "No threats are open",
      disabled: threats.length === 0,
    },
  ].filter(Boolean);
  // A threats file is named for its set; every open set's for the only one with threats, else plainly.
  const threatFileName = (setId) => {
    const withThreats = threatSets.sets.filter((set) => set.threats.length > 0);
    const named = setId ? withThreats.find((set) => set.id === setId) : withThreats.length === 1 ? withThreats[0] : null;
    return named?.name || "threats";
  };
  const [showUnitBuilder, setShowUnitBuilder] = useState(false);

  const {
    savedRoutes,
    isLoadingSaved,
    savedRoutesError,
    fetchSavedRoutes,
    saveSketch,
    saveMission,
    updateSketch,
    updateMission,
    loadSavedRoute,
    loadSavedRouteFile,
    deleteSavedRoute,
  } = useSavedRoutes();

  // The route sets in this session: the sketched routes, each saved set opened beside them, then each
  // imported mission file.
  // The set this session's new sketches go into (null: its own sketches), once there is more than one to choose from.
  const [sketchTarget, setSketchTarget] = useState(null);
  const sketchTargetId = sketchSets.some((set) => set.setId === sketchTarget) ? sketchTarget : null;
  const routeSets = useMemo(() => {
    // Control measures (FLOTs, phase lines) are sets of their own, with no routes: `measures`. A line saved in a route set
    // before they were is still that set's, until it is moved out (keepLinesOnTheirOwn).
    const sketched = sessionSets(sketchSets, { flots: flotTools.flots, phaseLines: phaseLineTools.phaseLines }, isOpenedSetId);
    const routeSetCount = sketched.filter((set) => !set.measures).length;
    const sets = sketched.map(({ setId, routes, flots, phaseLines, measures }) => ({
      key: setId ?? SKETCHES,
      kind: "sketch",
      routes,
      flots,
      phaseLines,
      ...(measures ? { measures } : {}),
      target: !measures && routeSetCount > 1 && (setId ?? null) === sketchTargetId,
    }));
    const byFile = new Map();
    importedRoutes.forEach((route) => {
      if (!byFile.has(route.fileId)) {
        const set = { key: route.fileId, kind: "mission", fileName: route.fileName, routes: [] };
        byFile.set(route.fileId, set);
        sets.push(set);
      }
      byFile.get(route.fileId).routes.push(route);
    });
    return sets;
  }, [importedRoutes, sketchSets, flotTools.flots, phaseLineTools.phaseLines, sketchTargetId]);

  const routeSaves = useRouteSaves({
    sets: routeSets,
    library: { savedRoutes, fetchSavedRoutes, saveSketch, updateSketch, saveMission, updateMission, serializeFile },
    signedIn: Boolean(user),
    onOpenLibrary: () => openLibrary("routes"),
  });

  // The live sandtable (docs/MISSION_BRIEF.md §2.8): the workspace a brief is being presented in ({ pack }), or null.
  const [presented, setPresented] = useState(null);
  // True while the map shows a place a grid link asked for, until the person moves on (sets a target, switches pack).
  const gridLinkShown = useRef(false);

  // --- Mission Packs: one open at a time, in place of the Library (docs/MENU_REDESIGN.md §8) ----------
  const packs = usePackWorkspace({
    enabled: feat.mission_packs,
    user,
    toast,
    dock,
    // The Pack panel is put away while a brief is presented: nobody is looking at it.
    presenting: Boolean(presented),
    // A grid link's place is on the map: the remembered pack's first LZ/PZ is not opened over it.
    keepMap: gridLinkShown,
    lz: {
      workspace: lzWorkspace.workspace,
      importDiagram: lzWorkspace.importDiagram,
      applyRemoteDiagram: lzWorkspace.applyRemoteDiagram,
      removeDiagram,
      setActiveDiagram,
      hydrateWorkspace: lzWorkspace.hydrateWorkspace,
    },
    sketch: {
      sketchedRoutes,
      flots: flotTools.flots,
      setFlotsOf: flotTools.setFlotsOf,
      phaseLines: phaseLineTools.phaseLines,
      setPhaseLinesOf: phaseLineTools.setPhaseLinesOf,
      loadSketchRoutes,
      replaceRouteSet,
      removeRouteSet,
      moveSketchRoute,
    },
    points: { pointSets: localPoints.pointSets, setPointSets: localPoints.setPointSets },
    threats: {
      on: feat.threats,
      packSets: threatSets.packSets,
      setPackSets: threatSets.setPackSets,
      fetchMasks: threatSets.fetchMissingPackMasks,
    },
    library: {
      history,
      savedRoutes,
      // A route set's whole record, for its routes to join a set the pack has (the Add dialogs' "goes into").
      loadRoute: loadSavedRoute,
      savedPointSets: localPoints.savedPointSets,
      // No tab for an account that cannot keep threats in a Library, or copy them into a pack.
      savedThreatSets: threatSets.canSave ? threatSets.savedSets : undefined,
      savedDocuments: documentsInLibrary ? documents.entries : undefined,
      savedMapLayers: mapLayersInLibrary ? mapLayerLibrary.entries : undefined,
      refreshAll: () => {
        fetchHistory();
        fetchSavedRoutes();
        localPoints.fetchSavedPointSets();
        if (threatSets.canSave) threatSets.fetchSavedSets();
        if (documentsInLibrary) documents.refresh();
        if (mapLayersInLibrary) mapLayerLibrary.refresh();
      },
    },
    documents,
    onOpenLibrary: () => openLibrary("lz"),
  });
  const inPack = Boolean(packs.open);
  // The imported map layers the map draws: the Library's and the open pack's, each switched on, and at its opacity, in this browser
  // (docs/MAP_LAYERS.md §7). A pack's are every member's to draw, the feature or not, as its documents are every member's to read.
  const drawsMapLayers = user != null && (feat.map_layers || inPack);
  const mapLayers = useMapLayers({
    enabled: drawsMapLayers,
    library: mapLayerLibrary,
    pack: packs.open,
    packItems: packs.items,
    refreshPack: packs.refresh,
    toast,
  });
  const packLayerOf = (item) => mapLayers.layerOf(packLayerKey(packs.open, item.uuid));
  const packItemsByUuid = new Map(packs.items.map((item) => [item.uuid, item]));

  // --- The LZ survey book (docs/LZ_SURVEYS.md): admins only, a window of its own over the planning frame -------------
  const [surveysOpen, setSurveysOpen] = useState(false);

  // --- The mission brief (docs/MISSION_BRIEF.md): from the open pack, else from this session ----------------------
  const [briefOpen, setBriefOpen] = useState(false);
  // A brief is presented only in the workspace it was begun in, and only while the feature is on: leaving the pack (or the
  // pack going) ends it in the same render, so the map comes back to the new workspace's LZ/PZ.
  const presenting = Boolean(presented) && feat.mission_brief && presented.pack === (packs.open ?? null);
  useEffect(() => {
    if (presented && !presenting) setPresented(null);
  }, [presented, presenting]);
  const brief = useBrief({
    enabled: feat.mission_brief,
    // The live sandtable reads the brief too: its answers and the weather at the planned times.
    active: briefOpen || presenting,
    user,
    pack: inPack ? { name: packs.meta?.name ?? "", items: packs.items, edit: packs.edit, readOnly: packs.readOnly } : null,
    session: { name: "", diagrams, routeSets },
    threats: feat.threats ? threats : NO_THREATS,
    aircraftProfiles,
    missionAircraft: activeProfile?.slug ?? null,
    toast,
  });
  // The live sandtable (docs/MISSION_BRIEF.md §2.8): the brief walked on the map, with the planning frame put away and
  // nothing in it taking an edit until it ends.
  const openPack = packs.open ?? null;
  const setPresenting = useCallback((on) => setPresented(on ? { pack: openPack } : null), [openPack]);
  const sandtable = useSandtable({ model: brief.model, on: presenting, setOn: setPresenting, loading: brief.loading });
  const presentBrief = () => {
    setBriefOpen(false);
    setContextMenu(null);
    setIsMobileMenuOpen(false);
    // The 3D view is a planning window; the others (a unit, a threat, an export…) are put away with the frame.
    setIs3DOpen(false);
    // The others in a pack stop seeing this person's pointer: it no longer follows the mouse while they brief.
    if (inPack) packs.pointAt?.(null);
    sandtable.start();
  };
  const packReadOnly = inPack && packs.readOnly;
  const editable = !packReadOnly;
  const diagramReadinessText = diagramReadiness({ hasTarget: hasActiveTarget, analyzed: canEditGraphics, editable });

  // --- The phone's frame (feature/phoneFrame; 850 px and below): the search is the top of the screen, the tools over
  // the map come in the order the app is used, and a tap on the map puts everything but the search away. -------------
  // The Leaflet map once it is made: the zoom buttons work it, and Set Target reads its middle, where the crosshair is.
  const [map, setMap] = useState(null);
  const shellMapRef = useRef(null);
  const mapHeight = useElementHeight(shellMapRef, isMobile);
  const drawingOnMap = isDrawingLZ || isSketching || backstopTools.isDrawing || drawingLine;
  const phoneFrame = usePhoneFrame({
    phone: isMobile,
    drawing: drawingOnMap,
    presenting,
    step: `${activeDiagramId ?? ""}:${railStage({ hasTarget: hasActiveTarget, analyzed: canEditGraphics, drawingBoundary: isDrawingLZ })}`,
  });
  phoneFrameRef.current = phoneFrame;
  // Set up here, once it is known whether this person may change the pack: where they may not, an LZ
  // card's capture area is theirs alone (useCaptureArea).
  const captureArea = useCaptureArea({
    own: !editable,
    diagramId: activeDiagramId,
    shared: activeGraphics.exportBox ?? null,
    setShared: setExportBox,
  });
  const {
    exportBox,
    setExportBox: setCaptureArea,
    isExporting,
    setIsExporting,
    exportProgress,
    setExportProgress,
    isExportModalOpen,
    setIsExportModalOpen,
    exportSuccess,
    cardMap,
    enableExportMode,
    updateExportBox,
    deleteExportBox,
    handleExportComplete,
    handleFinalExport,
  } = useExport(targetLocation, captureArea);
  // The pack's route set new routes go into (the last one chosen, else the first).
  const [packRouteTarget, setPackRouteTarget] = useState(null);
  // A pack's control measures are an item with no routes, holding lines or named for them (its last line may have gone).
  const packSetOf = (uuid) => {
    const setId = packs.packRoutes.setIdOf(uuid);
    return {
      routes: sketchedRoutes.filter((route) => route.setId === setId),
      flots: flotTools.flots.filter((flot) => flot.setId === setId),
      phaseLines: phaseLineTools.phaseLines.filter((line) => line.setId === setId),
    };
  };
  const isPackMeasures = (uuid) => isMeasuresSet(packSetOf(uuid), packItemsByUuid.get(uuid)?.name === MEASURES_NAME);
  const packRouteSetFor = () => {
    const takesRoutes = packs.packRoutes.open.filter((uuid) => !isPackMeasures(uuid));
    return takesRoutes.includes(packRouteTarget) ? packRouteTarget : takesRoutes[0] ?? null;
  };

  const handleLoadSavedRoute = async (entry) => {
    if (entry.kind === "mission") {
      const file = await loadSavedRouteFile(entry.id, entry.file_name);
      const { fileId } = await importMsnxFile(file);
      routeSaves.adopt(fileId, entry);
    } else {
      const record = await loadSavedRoute(entry.id);
      const routes = record.route_data?.routes ?? [];
      const lines = flotsFromData(record.route_data).length + phaseLinesFromData(record.route_data).length;
      if (routes.length === 0 && lines === 0) throw new Error("This save contains no routes.");
      // A save with no routes is control measures, a set of its own: it is never this session's routes, nor joins them.
      const setId =
        routes.length === 0
          ? newMeasuresSetId()
          : openSavedRoutes(routes, { beside: flotTools.hasSessionFlots() || phaseLineTools.hasSessionPhaseLines() });
      flotTools.openSavedFlots(setId, record.route_data);
      phaseLineTools.openSavedPhaseLines(setId, record.route_data);
      routeSaves.adopt(setId ?? SKETCHES, entry);
    }
  };

  const handleDeleteSavedRoute = async (id) => {
    await deleteSavedRoute(id);
    routeSaves.recordChanged(id, { deleted: true });
  };

  const beginRouteSketch = () => {
    if (backstopTools.isDrawing || drawingLine) {
      toast({ tone: "warn", message: DRAWING_ALREADY });
      return;
    }
    startSketch();
  };

  const toggleRouteSketch = () => {
    if (!isSketching) {
      beginRouteSketch();
      return;
    }
    if (draftPoints.length < 2) {
      cancelSketch();
      return;
    }
    const defaultName = `ROUTE ${sketchedRoutes.length + 1}`;
    // Cancelling the name keeps the sketch going.
    setNameAsk({
      title: "Name the route",
      subtitle: `${draftPoints.length} points. You can rename it later.`,
      icon: "route",
      initialName: defaultName,
      confirmLabel: "Finish route",
      upperCase: true,
      onConfirm: (name) => {
        const label = name || defaultName;
        if (inPack) {
          const target = packRouteSetFor() ?? packs.packRoutes.createItem();
          if (target) {
            setPackRouteTarget(target);
            finishSketch(label, packs.packRoutes.setIdOf(target));
          }
        } else {
          finishSketch(label, sketchTargetId);
        }
        setNameAsk(null);
      },
    });
  };

  // Stable identities: these are handed to the memoized route layers, which
  // render a marker per route point (hundreds, for a real AMPS mission).
  const handleInsertPointContextMenu = useCallback((routeId, lat, lon, x, y) => {
    setContextMenu({ x, y, type: "route-line", routeId, lat, lon });
  }, []);

  /** Export .msnx for one route set, with the threats beside it as a .ths when asked. */
  const exportRouteSet = (set, withThreats) =>
    exportRouteSetFiles(set, {
      withThreats,
      threatCount: threats.length,
      exportMission: exportFile,
      exportSketches,
      exportThreats: exportThsFile,
      toast,
    });

  // A route set being closed with unsaved changes asks first.
  const [closingSet, setClosingSet] = useState(null);
  const dropRouteSet = (set) => {
    if (set.kind === "mission") closeMission(set.routes[0]?.fileId);
    else removeRouteSet(set.key === SKETCHES ? null : set.key);
    flotTools.setFlotsOf(set.key === SKETCHES ? null : set.key, []);
    phaseLineTools.setPhaseLinesOf(set.key === SKETCHES ? null : set.key, []);
  };
  const closeRouteSet = (set) => {
    // A set with nothing in it has nothing to lose.
    const holdsSomething = set.routes.length > 0 || lineCount(set) > 0;
    if (holdsSomething && routeSaves.stateOf(set.key).dirty) setClosingSet(set);
    else dropRouteSet(set);
  };

  // -- Arranging routes: a new set, a route moved to another set, two routes made one, a route's colour --
  /** The id the sketch files a set's routes under (useRouteSketch's `setId`). */
  const setIdOfRouteSet = (set) => (set.pack ? packs.packRoutes.setIdOf(set.key) : set.key === SKETCHES ? null : set.key);
  const PACK_REFUSED = "The pack did not take the new set.";

  /** A new, empty route set, which new sketches then go into. Asks its name first. */
  const askNewRouteSet = (suggested) => {
    setNameAsk({
      title: "New route set",
      subtitle: "Routes you sketch next go into it. You can also move routes here from another set.",
      icon: "route",
      initialName: suggested,
      confirmLabel: "Make the set",
      upperCase: true,
      onConfirm: (name) => {
        if (inPack) {
          const uuid = packs.packRoutes.createItem(name);
          if (!uuid) throw new Error(PACK_REFUSED);
          setPackRouteTarget(uuid);
        } else {
          const setId = newRouteSet();
          routeSaves.rename(setId, name);
          setSketchTarget(setId);
        }
        setNameAsk(null);
      },
    });
  };

  /** `destination`: `{ key }` for a set that is here, `{ newName }` for one made now. */
  const moveRouteToSet = (from, routeId, destination) => {
    const route = from.routes.find((r) => r.id === routeId);
    if (!route) return;
    let toSetId;
    let toName;
    if (destination.newName) {
      toName = destination.newName;
      if (inPack) {
        const uuid = packs.packRoutes.createItem(toName);
        if (!uuid) {
          toast({ tone: "error", message: PACK_REFUSED });
          return;
        }
        toSetId = packs.packRoutes.setIdOf(uuid);
      } else {
        toSetId = newRouteSet();
        routeSaves.rename(toSetId, toName);
      }
    } else {
      const to = routePanelSets.find((set) => set.key === destination.key);
      if (!to || to.kind === "mission" || to.measures) return;
      toSetId = setIdOfRouteSet(to);
      toName = routePanelState(to.key).name;
    }
    // In a pack, a set its last route leaves goes from the pack (usePackRoutes.moveRoute).
    const moved = from.pack
      ? packs.packRoutes.moveRoute(routeId, from.key, packLocalRef(toSetId)?.item)
      : (moveSketchRoute(routeId, toSetId, setIdOfRouteSet(from)), { emptied: false });
    if (!moved) return;
    const left = moved.emptied ? ` ${routePanelState(from.key).name} had nothing else in it, so it left the pack.` : "";
    toast({ message: `Moved ${route.name} to ${toName}.${left}` });
  };

  const combineRoutesOfSet = (set, firstId, secondId) => {
    const first = set.routes.find((r) => r.id === firstId);
    const second = set.routes.find((r) => r.id === secondId);
    if (!first || !second) return;
    if (combineSketchRoutes(firstId, secondId)) toast({ message: `Added ${second.name} to the end of ${first.name}.` });
  };

  const handleAddThreatHere = () => {
    setContextMenu(null);
    if (packs.open && packs.readOnly) {
      toast({ tone: "warn", message: "This pack is read-only, so nothing new can be added to it." });
      return;
    }
    beginAddThreat(contextMenu.lat, contextMenu.lon);
  };

  const handleSketchPointContextMenu = useCallback((routeId, pointId, x, y) => {
    setContextMenu({ x, y, type: "sketch-point", routeId, pointId });
  }, []);

  // Right-click while drawing a route: add a designated point right there.
  const handleDraftPointContextMenu = (lat, lon, x, y) => {
    setContextMenu({ x, y, type: "draft-point", lat, lon });
  };

  // "+" on a local point's popup: snap the active route's line to that point.
  // While drawing, it extends the draft; otherwise it appends to the most
  // recent sketched route.
  const handleAddLocalPointToRoute = (localPoint) => {
    const name = (localPoint.name || "POINT").toUpperCase();
    // Carry the local point's charted elevation so the route uses it instead of
    // the DEM at that point.
    const chartElevationFt =
      typeof localPoint.elevationFt === "number" ? localPoint.elevationFt : undefined;
    if (isSketching) {
      addDraftPoint(localPoint.lat, localPoint.lon, { ptType: "turn", name, chartElevationFt });
    } else if (sketchedRoutes.length > 0) {
      const target = sketchedRoutes[sketchedRoutes.length - 1];
      appendSketchPoint(target.id, localPoint.lat, localPoint.lon, {
        name,
        ptType: "turn",
        chartElevationFt,
      });
    } else {
      toast({
        tone: "warn",
        message: "Start a route first (Sketch a route), then use + on a local point to snap the line to it.",
        action: { label: "Open Routes", onClick: () => dock.show("routes") },
      });
    }
  };

  const POINT_NAMES = { target: ".LZ", ip: ".RP", turn: ".CP" };
  const POINT_KINDS = { target: "LZ/PZ (target)", ip: "RP or IP", turn: "checkpoint" };

  /** Asks for a route point's name, then `apply(name)`. */
  const askPointName = (ptType, initialName, apply) => {
    setContextMenu(null);
    setNameAsk({
      title: "Name the point",
      subtitle: `A ${POINT_KINDS[ptType] ?? "route point"}. AMPS shows this name.`,
      icon: "mapPin",
      initialName,
      confirmLabel: "OK",
      upperCase: true,
      onConfirm: (name) => {
        apply(name || initialName);
        setNameAsk(null);
      },
    });
  };

  const handleAddDesignatedDraftPoint = (ptType) => {
    const { lat, lon } = contextMenu;
    askPointName(ptType, POINT_NAMES[ptType] || ".CP", (name) => addDraftPoint(lat, lon, { ptType, name }));
  };

  const findSketchPoint = (routeId, pointId) =>
    sketchedRoutes
      .find((r) => r.id === routeId)
      ?.points.find((p) => p.id === pointId);

  const handleDesignatePoint = (kind, ptType) => {
    const { routeId, pointId } = contextMenu;
    if (kind === "amps") {
      const current = findSketchPoint(routeId, pointId);
      askPointName(ptType, current?.name || POINT_NAMES[ptType] || ".CP", (name) =>
        designateSketchPoint(routeId, pointId, { kind: "amps", ptType, name }),
      );
      return;
    }
    designateSketchPoint(routeId, pointId, { kind: "shaping" });
    setContextMenu(null);
  };

  const handleRenameSketchPoint = () => {
    const { routeId, pointId } = contextMenu;
    const current = findSketchPoint(routeId, pointId);
    const ptType = current?.ptType ?? "turn";
    askPointName(ptType, current?.name || ".CP", (name) =>
      designateSketchPoint(routeId, pointId, { kind: "amps", ptType, name }),
    );
  };

  const handleDeleteSketchPoint = () => {
    removeSketchPoint(contextMenu.routeId, contextMenu.pointId);
    setContextMenu(null);
  };

  // A named point on the line, in one step, rather than adding one and then designating it.
  const handleInsertCheckpoint = () => {
    const { routeId, lat, lon } = contextMenu;
    askPointName("turn", POINT_NAMES.turn, (name) => insertSketchPoint(routeId, lat, lon, { ptType: "turn", name }));
  };

  const isSketchRoute = (routeId) => sketchedRoutes.some((route) => route.id === routeId);
  const pointStays =
    contextMenu?.type === "sketch-point"
      ? whyPointStays(sketchedRoutes.find((route) => route.id === contextMenu.routeId), contextMenu.pointId)
      : null;

  const handleInsertPointConfirm = () => {
    try {
      // Found by where it is, not by its id: a Mission Pack's routes keep whatever ids they came with.
      if (isSketchRoute(contextMenu.routeId)) {
        insertSketchPoint(contextMenu.routeId, contextMenu.lat, contextMenu.lon);
      } else {
        insertPoint(contextMenu.routeId, contextMenu.lat, contextMenu.lon);
      }
    } catch (err) {
      toast({ tone: "error", message: `The point could not be added: ${err.message}` });
    }
    setContextMenu(null);
  };

  const startDiagramAtTarget = useCallback(
    (target, mgrs) => {
      const normalizedMgrs = (mgrs || "").trim();
      if (packs.open && packs.readOnly) {
        toast({ tone: "warn", message: "This pack is read-only, so nothing new can be added to it." });
        return null;
      }
      const diagramId = packs.open
        ? packs.packLz.createItem(target, { mgrs: normalizedMgrs })
        : startDiagram(target, {
            mgrs: normalizedMgrs,
            mapData: { mgrs: normalizedMgrs },
          });
      if (!diagramId) return null;

      // A new target deliberately starts a new active diagram. Existing work
      // remains in the workspace, untouched, until the user switches back or
      // saves it. Nothing is copied or regenerated from the previous target.
      setGridInput(normalizedMgrs || gridInput);
      setDrawingPoints([]);
      setIsDrawingLZ(false);
      setEditingUnit(null);
      setContextMenu(null);
      return diagramId;
    },
    [gridInput, startDiagram, packs, toast],
  );

  const handleSelectDiagram = useCallback(
    (diagramId) => {
      if (!diagramId) return;
      const nextDiagram = workspaceRef.current?.diagramsById?.[diagramId];
      setActiveDiagram(diagramId);
      if (nextDiagram?.target?.mgrs) setGridInput(nextDiagram.target.mgrs);
      setDrawingPoints([]);
      setIsDrawingLZ(false);
      setEditingUnit(null);
      setContextMenu(null);
    },
    [setActiveDiagram],
  );

  const applyMapState = useCallback(
    (snapshot, historyEntry) => {
      if (!snapshot) return;

      const savedId = historyEntry?.id ?? snapshot?.savedId ?? null;
      const name = historyEntry?.name ?? snapshot?.name ?? "";
      const loadedId = importLegacySnapshot(snapshot, { savedId, name });
      const loadedMgrs =
        snapshot?.target?.mgrs ??
        snapshot?.mapData?.mgrs ??
        snapshot?.gridInput ??
        "";
      if (loadedMgrs) setGridInput(loadedMgrs);
      if (snapshot?.mapStyle) setMapStyle(snapshot.mapStyle);
      setDrawingPoints([]);
      setIsDrawingLZ(false);
      setEditingUnit(null);
      setContextMenu(null);
      return loadedId;
    },
    [importLegacySnapshot],
  );

  // The grid of a clicked point, worked out in the browser (utils/mgrs gives
  // the backend's exact answer), so the menu opens with it already filled in.
  // Lat/long only at the poles, which MGRS covers with a different projection.
  const gridAt = (lat, lon) => toMgrs(lat, lon) ?? convertToLatLongString(lat, lon);

  const handleMapRightClick = (lat, lon, x, y) => {
    setContextMenu({ x, y, type: "map", lat, lon });
    setClickedGrid(gridAt(lat, lon));
  };

  const handleSetAsTarget = () => {
    if (!contextMenu) return;
    startDiagramAtTarget([contextMenu.lat, contextMenu.lon], clickedGrid);
  };

  // The phone's Set Target: the target goes where the crosshair is, the middle of the map that shows (read from the
  // map as it is now, not from its last settled move).
  const setTargetAtCrosshair = () => {
    const middle = map?.getCenter?.().wrap();
    const [lat, lon] = middle ? [middle.lat, middle.lng] : mapCenter;
    gridLinkShown.current = false;
    startDiagramAtTarget([lat, lon], gridAt(lat, lon));
  };

  // A phone has no room for a line of instructions beside the tool: starting to draw says how, once.
  const togglePhoneDrawing = () => {
    const starting = !isDrawingLZ && hasActiveTarget && !backstopTools.isDrawing && !drawingLine;
    toggleDrawingMode();
    if (starting) toast({ tone: "info", message: "Tap the map at each corner of the LZ/PZ, then Finish LZ." });
  };

  // 2. LZ Right-Click Handler
  const handleLZRightClick = (lat, lon, x, y) => {
    setContextMenu({ x, y, type: "lz", lat, lon });
    setClickedGrid(gridAt(lat, lon));
  };

  // 3. Drawing Controls
  const toggleDrawingMode = () => {
    if (!hasActiveTarget) {
      toast({ tone: "warn", message: "Set a target on the map before drawing an LZ/PZ boundary." });
      return;
    }
    if (backstopTools.isDrawing || drawingLine) {
      toast({ tone: "warn", message: DRAWING_ALREADY });
      return;
    }

    if (isDrawingLZ) {
      // Finish drawing
      if (drawingPoints.length > 2) {
        setDrawnLZ(drawingPoints, { key: boundaryVisit.current, label: "Draw boundary" });
      }
      setIsDrawingLZ(false);
      setDrawingPoints([]);
    } else {
      // Start drawing
      // Changing an already analyzed boundary makes the existing analysis
      // stale. Keep its graphics, but require analysis again before edits.
      // Starting and finishing are one thing done: undoing it brings the analysis back.
      boundaryVisit.current = `boundary-${nextStepSeq()}`;
      if (activeDiagram?.status === "analyzed") {
        resetAnalysis(activeDiagram.id, { key: boundaryVisit.current, label: "Draw boundary" });
      }
      setDrawnLZ(null, { key: boundaryVisit.current, label: "Draw boundary" });
      setDrawingPoints([]);
      setIsDrawingLZ(true);
    }
  };

  // A backstop is drawn with clicks on the map, as a boundary and a route are, so only one of them is under way at a time.
  const toggleBackstopDrawing = () => {
    if (backstopTools.isDrawing) {
      if (backstopTools.draftPoints.length >= 2) backstopTools.finishDrawing();
      else backstopTools.cancelDrawing();
      return;
    }
    if (isDrawingLZ || isSketching || drawingLine) {
      toast({ tone: "warn", message: DRAWING_ALREADY });
      return;
    }
    if (canEditGraphics && editable) backstopTools.startDrawing();
  };
  // A draft belongs to the LZ/PZ it was begun on, and one that can no longer be edited (a pack finished meanwhile) has none.
  const canDrawBackstop = canEditGraphics && editable && !presented;
  useEffect(() => {
    backstopTools.cancelDrawing();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [activeDiagramId, canDrawBackstop]);

  // A FLOT and a phase line are graphics of their own, in no route set (the owner, 2026-11-15): `finish(setId)` puts one in
  // this session's control measures, or in a pack in the pack's, an item of its own made when the first line is drawn.
  const packMeasuresFor = () => packs.packRoutes.open.find(isPackMeasures) ?? packs.packRoutes.createItem(MEASURES_NAME, { measures: true });
  // In a session: its own control measures, or with none of its own yet the set of them that is open (one opened from the
  // Library goes on being added to, and is saved where it came from).
  const sessionMeasuresFor = () => {
    const open = routeSets.filter((set) => set.measures && isMeasuresSetId(set.key)).map((set) => set.key);
    return open.includes(MEASURES) ? MEASURES : open[0] ?? MEASURES;
  };
  const finishIntoMeasures = (finish) => {
    if (!inPack) {
      finish(sessionMeasuresFor());
      return;
    }
    const target = packMeasuresFor();
    if (target) finish(packs.packRoutes.setIdOf(target));
  };
  // The lines saved with a route set (before control measures were sets of their own) are moved out of it, to stand alone.
  const keepLinesOnTheirOwn = (set) => {
    const from = setIdOfRouteSet(set);
    const holder = inPack ? packMeasuresFor() : null;
    if (inPack && !holder) return;
    const to = inPack ? packs.packRoutes.setIdOf(holder) : sessionMeasuresFor();
    flotTools.moveFlotsOf(from, to);
    phaseLineTools.movePhaseLinesOf(from, to);
    toast({ message: `Moved out of ${routePanelState(set.key).name}. They are on their own now, under Control measures.` });
  };
  const startFlotDrawing = () => {
    if (isDrawingLZ || isSketching || backstopTools.isDrawing || phaseLineTools.isDrawing) {
      toast({ tone: "warn", message: DRAWING_ALREADY });
      return;
    }
    if (editable) flotTools.startDrawing();
  };
  const finishFlotDrawing = () => finishIntoMeasures((setId) => flotTools.finishDrawing(setId));
  // The sidebar's FLOT button, as its Route button is: on again it finishes the line, or drops one too short to be a line.
  const toggleFlotDrawing = () => {
    if (!flotTools.isDrawing) startFlotDrawing();
    else if (flotTools.draftPoints.length >= 2) finishFlotDrawing();
    else flotTools.cancelDrawing();
  };

  const startPhaseLineDrawing = () => {
    if (isDrawingLZ || isSketching || backstopTools.isDrawing || flotTools.isDrawing) {
      toast({ tone: "warn", message: DRAWING_ALREADY });
      return;
    }
    if (editable) phaseLineTools.startDrawing();
  };
  // A phase line is finished under a name, as a route is. Cancelling the name keeps the line going.
  const finishPhaseLineDrawing = () => {
    if (phaseLineTools.draftPoints.length < 2) return;
    const suggested = nextPhaseLineName(shownPhaseLines);
    setNameAsk({
      title: "Name the phase line",
      subtitle: "It is drawn with PL and this name at each end. You can rename it later.",
      icon: "pencil",
      initialName: suggested,
      confirmLabel: "Finish phase line",
      upperCase: true,
      maxLength: PHASE_LINE_NAME_MAX,
      onConfirm: (name) => {
        finishIntoMeasures((setId) => phaseLineTools.finishDrawing(cleanPhaseLineName(name) || suggested, setId));
        setNameAsk(null);
      },
    });
  };
  const togglePhaseLineDrawing = () => {
    if (!phaseLineTools.isDrawing) startPhaseLineDrawing();
    else if (phaseLineTools.draftPoints.length >= 2) finishPhaseLineDrawing();
    else phaseLineTools.cancelDrawing();
  };
  const askPhaseLineName = (id) => {
    const line = phaseLineTools.phaseLines.find((candidate) => candidate.id === id);
    if (!line) return;
    setContextMenu(null);
    setNameAsk({
      title: "Rename the phase line",
      subtitle: "It is drawn with PL and this name at each end.",
      icon: "pencil",
      initialName: line.name ?? "",
      confirmLabel: "Rename",
      upperCase: true,
      maxLength: PHASE_LINE_NAME_MAX,
      onConfirm: (name) => {
        phaseLineTools.renamePhaseLine(id, name);
        setNameAsk(null);
      },
    });
  };
  // A draft belongs to the workspace it was begun in, and a pack that can no longer be edited, or a brief being presented, has none.
  useEffect(() => {
    flotTools.cancelDrawing();
    phaseLineTools.cancelDrawing();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [packs.open, editable, Boolean(presented)]);

  // A place chosen in the target field (TargetField: a grid or a lat/long in any notation, read in the
  // browser with no call to the API) starts a new LZ/PZ there; startDiagramAtTarget writes its grid into
  // the field, so a pasted coordinate is seen to become the MGRS the rest of the app uses.
  const chooseTarget = (choice) => {
    // A place from the search is flown to, with Set as target one tap away, as a grid link is: nothing is made yet.
    if (choice.place) {
      choosePlaceRef.current(choice);
      return;
    }
    gridLinkShown.current = false;
    startDiagramAtTarget([choice.lat, choice.lon], choice.mgrs);
    setIsMobileMenuOpen(false); // Closes the menu if they chose from the sidebar
  };
  // Where the map is, so the field offers the nearer of an unsigned pair's readings first.
  const targetNear = useMemo(() => ({ lat: mapCenter[0], lon: mapCenter[1] }), [mapCenter]);

  // A grid to send (docs/GRID_SHARING.md): { mgrs, lat, lon, label? }, shown in the Share dialog.
  const [shareGrid, setShareGrid] = useState(null);
  const shareAt = (lat, lon, label) => {
    const mgrs = toMgrs(lat, lon);
    if (mgrs) setShareGrid({ mgrs, lat, lon, label });
  };
  const shareDiagramGrid = (id) => {
    const diagram = lzWorkspace.workspace.diagramsById[id];
    const target = diagram?.target;
    if (!target || !Number.isFinite(target.lat) || !Number.isFinite(target.lon)) return;
    setShareGrid({ mgrs: target.mgrs || toMgrs(target.lat, target.lon), lat: target.lat, lon: target.lon, label: diagram.name || "" });
  };

  // A grid link (#grid=…, taken out of the address in index.jsx, or later by hashchange in a tab already open):
  // the map goes there and the target field holds it, with Set as target one tap away. Nothing is made until
  // the person chooses. The action calls the newest chooseTarget, whatever pack has opened since.
  const [flyTo, setFlyTo] = useState(null);
  const flights = useRef(0);
  const chooseTargetRef = useRef(chooseTarget);
  chooseTargetRef.current = chooseTarget;
  const showGridLink = useCallback(() => {
    const link = takeGridLink();
    if (!link) return;
    if (link.unread) {
      toast({ tone: "warn", message: "That grid link could not be read: it may have been cut short." });
      return;
    }
    const { choice, name } = link;
    gridLinkShown.current = true;
    setGridInput(choice.mgrs);
    flights.current += 1;
    // A new key each time, so the same grid linked again flies again.
    setFlyTo({ lat: choice.lat, lon: choice.lon, key: String(flights.current) });
    toast({
      tone: "info",
      message: `${name ? `${name}, ` : ""}${choice.mgrs}, from a link.`,
      action: { label: "Set as target", onClick: () => chooseTargetRef.current(choice) },
    });
  }, [toast]);
  // A place chosen in the search (docs/PLACE_SEARCH.md §6): the map goes there and the field holds its grid.
  const choosePlace = useCallback((choice) => {
    const { place, label, ...grid } = choice;
    gridLinkShown.current = true;
    setGridInput(grid.mgrs);
    flights.current += 1;
    setFlyTo({ lat: grid.lat, lon: grid.lon, zoom: placeZoom(place), key: String(flights.current) });
    setIsMobileMenuOpen(false);
    toast({
      tone: "info",
      message: `${label ? `${label}, ` : ""}${grid.mgrs}.`,
      action: { label: "Set as target", onClick: () => chooseTargetRef.current(grid) },
    });
  }, [toast]);
  const choosePlaceRef = useRef(choosePlace);
  choosePlaceRef.current = choosePlace;
  useEffect(() => {
    showGridLink();
    const onHash = () => {
      if (captureGridLink()) showGridLink();
    };
    window.addEventListener("hashchange", onHash);
    return () => window.removeEventListener("hashchange", onHash);
  }, [showGridLink]);
  // Another pack opened is the person moving on: its first LZ/PZ opens as it always does.
  const packShownWith = useRef(packs.open);
  useEffect(() => {
    if (packShownWith.current !== packs.open) gridLinkShown.current = false;
    packShownWith.current = packs.open;
  }, [packs.open]);

  // --- The redesign's frame: top bar, dock, Library and imports (docs/MENU_REDESIGN.md) --------

  // A flight plan or GPX says where a route goes and nothing of how it is flown: it starts from the
  // mission aircraft's defaults, as a route sketched by hand does.
  const plannedRoutes = (parsed) => parsed.routes.map((route) => ({ ...route, plan: defaultRoutePlan(activeProfile) }));

  // Always a set of its own, named for the file: joined to this session's sketches it would be saved with them.
  const openRouteFile = (parsed, { name } = {}) => {
    if (!feat.routes) throw new Error("Routes are off for this account.");
    const key = openSavedRoutes(plannedRoutes(parsed), { beside: true });
    const label = name || parsed.name;
    routeSaves.rename(key, label);
    return { key, name: label };
  };

  const exportPoints = (format, name, points) => {
    if (format === "gpx") {
      exportPointsGpx(name, points);
      return;
    }
    exportPointsLps(name, points).catch(() => toast({ tone: "error", message: `“${name}” could not be exported. Check the connection and try again.` }));
  };

  const savePointFromDialog = ({ setId, newSetName, point, pointId }) => {
    setPointAsk(null);
    if (setId && pointId) localPoints.updatePoint(setId, pointId, point);
    else if (setId) localPoints.addPoint(setId, point);
    else if (inPack) {
      if (!packs.packPoints.createItem(newSetName, [{ id: newPointId(), ...point }])) toast({ tone: "error", message: "The pack did not take the point." });
    } else localPoints.createPointSet(newSetName, [point]);
    dock.show("imports");
  };

  const saveOverlay = (overlay) =>
    overlayTools
      .save(overlay)
      .then(() => toast({ message: `Saved “${overlay.name}” to your Library`, action: { label: "Open Library", onClick: () => openLibrary("overlays") } }))
      .catch((err) => toast({ tone: "error", message: `“${overlay.name}” could not be saved: ${err.response?.data?.error ?? err.message}` }));

  const imports = useImports({
    pack: packs.packForPanels,
    threatsSaved: threatSets.canSave,
    overlaysSaved: Boolean(feat.cloud_save),
    documents: { on: feat.documents, saved: Boolean(feat.cloud_save), conversion: documents.conversion },
    mapLayers: { on: feat.map_layers, saved: Boolean(feat.cloud_save) },
    importers: {
      msnx: importMission,
      lps: (file, options) => localPoints.importLpsFile(file, options),
      ths: async (file, options) => {
        const count = await importThsFile(file, options);
        if (!count) throw new Error("No threats found in this file.");
        return count;
      },
      routefile: openRouteFile,
      overlay: (file, options) => overlayTools.importFile(file, options),
      document: (file, options) => documents.upload(file, options),
      maplayer: (file, { name, clientUuid }) => mapLayers.upload(file, { name, clientUuid }),
    },
    destinations: {
      library: {
        msnx: (result, item) => routeSaves.queueSave(result.fileId, item.name),
        lps: (set) => localPoints.savePointSet(set),
        routefile: (result) => routeSaves.queueSave(result.key, result.name),
        overlay: async (overlay) => {
          await saveOverlay(overlay);
        },
      },
      pack: {
        routefile: (parsed, { name } = {}) => {
          const target = packs.packRoutes.createItem(name || parsed.name);
          if (!target) throw new Error("The pack did not take them.");
          setPackRouteTarget(target);
          loadSketchRoutes(plannedRoutes(parsed), { setId: packs.packRoutes.setIdOf(target) });
        },
        lps: async (set) => movePointsToPack(set, { createItem: packs.packPoints.createItem, removePointSet: localPoints.removePointSet }),
        ths: async (file, { name } = {}) => {
          const parsed = await parseThsFile(file);
          if (!parsed.length) throw new Error("No threats found in this file.");
          if (!packs.packThreats.createItem(name || setNameFromFile(file.name), parsed)) throw new Error("The pack did not take them.");
          return parsed.length;
        },
        document: (file, options) => packs.uploadDocument(file, options),
        maplayer: (file, { name, item }) => mapLayers.upload(file, { name, pack: packs.open, item, packName: packs.meta?.name }),
      },
    },
    onDone: (allKinds, allImported = []) => {
      // A document is read, not put on the map: one that went into the pack shows the Pack panel, and one kept in the Library says
      // where it is (docs/DOCUMENTS.md §9.1). The rest go as they always have.
      const docs = allImported.filter((item) => item.kind === "document");
      if (docs.some((item) => item.destination === "library")) {
        toast({ message: "Kept in your Library under Documents.", action: { label: "Open Library", onClick: () => openLibrary("documents") } });
      }
      // A map layer is still being made: the Imports panel shows how it goes (feature/mapLayers).
      const madeLayers = allImported.some((item) => item.kind === "maplayer");
      const kinds = allKinds.filter((kind) => kind !== "document" && kind !== "maplayer");
      const imported = allImported.filter((item) => item.kind !== "document" && item.kind !== "maplayer");
      if (imported.length === 0) {
        if (madeLayers) dock.show("imports");
        else if (docs.some((item) => item.destination === "pack")) dock.show("pack");
        return;
      }
      // In a pack only the pack's own things are shown (docs/MISSION_PACKS.md §5a): say where a file that
      // went to the Library or stayed in this session is, and do not open an Imports panel that hides it.
      const elsewhere = inPack ? imported.filter((item) => item.kind === "msnx" || (["lps", "ths", "routefile"].includes(item.kind) && item.destination !== "pack")) : [];
      if (elsewhere.some((item) => item.kind === "msnx")) {
        toast({ tone: "info", message: "The mission file is in your Library session; packs hold sketched routes only. Switch to Library to see it." });
      }
      if (elsewhere.some((item) => item.kind === "lps")) {
        toast({ tone: "info", message: "The local points are in your Library session, not the pack. Switch to Library to see them." });
      }
      if (elsewhere.some((item) => item.kind === "routefile")) {
        toast({ tone: "info", message: "The routes are in your Library session, not the pack. Switch to Library to see them." });
      }
      if (elsewhere.some((item) => item.kind === "ths")) {
        toast({ tone: "info", message: "The threats are in your Library, not the pack. Switch to Library to see them." });
      }
      if (kinds.length === 1 && kinds[0] === "ths" && elsewhere.length === 0) dock.show("threats");
      else if (kinds.includes("msnx") || kinds.includes("routefile")) dock.show("routes");
      else if (imported.some((item) => !elsewhere.includes(item))) dock.show("imports");
    },
  });
  const pickers = {
    msnx: useFilePicker({ accept: ".msnx", onFiles: imports.begin }),
    lps: useFilePicker({ accept: ".lps,.LPS", multiple: true, onFiles: imports.begin }),
    ths: useFilePicker({ accept: ".ths,.THS", multiple: true, onFiles: imports.begin }),
    routefile: useFilePicker({ accept: ".fpl,.FPL,.gpx,.GPX", multiple: true, onFiles: imports.begin }),
    overlay: useFilePicker({ accept: ".kmz,.KMZ,.kml,.KML", multiple: true, onFiles: imports.begin }),
    document: useFilePicker({ accept: acceptFor(documents.conversion), multiple: true, onFiles: imports.begin }),
    maplayer: useFilePicker({ accept: ".mbtiles,.MBTILES,.tif,.TIF,.tiff,.TIFF,.pdf,.PDF", multiple: true, onFiles: imports.begin }),
    // The Library's own Upload: to the Library unless the person chooses the pack in the review.
    documentToLibrary: useFilePicker({ accept: acceptFor(documents.conversion), multiple: true, onFiles: (files) => imports.begin(files, { prefer: "library" }) }),
    any: useFilePicker({
      accept: `.msnx,.lps,.LPS,.ths,.THS,.fpl,.FPL,.gpx,.GPX,.kmz,.KMZ,.kml,.KML${feat.documents ? `,${acceptFor(documents.conversion)}` : ""}${feat.map_layers ? ",.mbtiles,.MBTILES,.tif,.TIF,.tiff,.TIFF,.pdf,.PDF" : ""}`,
      multiple: true,
      onFiles: imports.begin,
    }),
  };

  // The Library's lists, loaded once signed in: the LZ/PZ panel offers the recent LZ/PZs, and the
  // Save dialogs check a new name against what is already saved.
  const signedInId = user?.id ?? null;
  useEffect(() => {
    if (signedInId == null || !feat.cloud_save) return;
    fetchHistory();
    fetchSavedRoutes();
    localPoints.fetchSavedPointSets();
    overlayTools.fetchSaved();
    // Once per sign-in.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [signedInId]);

  const openSavedLz = async (entry) => {
    const snapshot = await loadMap(entry.id);
    const loadedId = applyMapState(snapshot, entry);
    if (loadedId) lzSaves.setSavedAt((prev) => ({ ...prev, [loadedId]: entry.updated_at }));
    dock.show("lz");
  };
  const sessionLzIds = new Set(diagrams.map((d) => d.savedId).filter((id) => id != null));
  const sessionRouteIds = new Set(routeSets.map((set) => routeSaves.stateOf(set.key).link?.id).filter((id) => id != null));
  const sessionPointIds = new Set(localPoints.pointSets.map((set) => set.savedId).filter((id) => id != null));
  const librarySources = {
    lz: {
      entries: history,
      loading: isLoadingHistory,
      error: historyError,
      openIds: sessionLzIds,
      refresh: fetchHistory,
      onOpen: openSavedLz,
      onDelete: async (entry) => {
        await deleteMap(entry.id);
        const open = Object.values(workspaceRef.current?.diagramsById ?? {}).find((d) => String(d.savedId) === String(entry.id));
        if (open) clearSaved(open.id);
      },
      onRenamed: (entry, name) => {
        const open = Object.values(workspaceRef.current?.diagramsById ?? {}).find((d) => String(d.savedId) === String(entry.id));
        if (!open) return;
        const wasDirty = open.dirty;
        lzWorkspace.setDiagramName(name, open.id);
        if (!wasDirty) markDirty(false, open.id);
      },
    },
    routes: {
      entries: savedRoutes,
      loading: isLoadingSaved,
      error: savedRoutesError,
      openIds: sessionRouteIds,
      refresh: fetchSavedRoutes,
      onOpen: async (entry) => {
        await handleLoadSavedRoute(entry);
        dock.show("routes");
      },
      onDelete: (entry) => handleDeleteSavedRoute(entry.id),
      onRenamed: (entry, name) => routeSaves.recordChanged(entry.id, { name }),
    },
    points: {
      entries: localPoints.savedPointSets,
      loading: localPoints.isLoadingSavedSets,
      error: localPoints.savedSetsError,
      openIds: sessionPointIds,
      refresh: localPoints.fetchSavedPointSets,
      onOpen: async (entry) => {
        await localPoints.loadSavedPointSet(entry);
        dock.show("imports");
      },
      onDelete: (entry) => localPoints.deleteSavedPointSet(entry.id),
      onRenamed: (entry, name) =>
        localPoints.setPointSets((prev) => prev.map((set) => (set.savedId === entry.id ? { ...set, name } : set))),
    },
    ...(feat.cloud_save
      ? {
          overlays: {
            entries: overlayTools.savedOverlays,
            loading: overlayTools.isLoadingSaved,
            error: overlayTools.savedError,
            openIds: new Set(overlayTools.overlays.map((overlay) => overlay.savedId).filter(Boolean)),
            refresh: overlayTools.fetchSaved,
            onOpen: async (entry) => {
              await overlayTools.openSaved(entry);
              dock.show("imports");
            },
            onDelete: (entry) => overlayTools.deleteSaved(entry.id),
            onRenamed: (entry, name) => overlayTools.renamedInLibrary(entry.id, name),
          },
        }
      : {}),
    ...(documentsInLibrary
      ? {
          documents: {
            entries: documents.entries,
            loading: documents.loading,
            error: documents.error,
            openIds: documents.openIds,
            refresh: documents.refresh,
            onOpen: async (entry) => documents.openLibrary(entry),
            onDelete: (entry) => documents.remove(entry),
            onRenamed: () => documents.refresh(),
            // Upload goes through the import review, as every file does (where it goes, its name).
            action: { icon: "upload", label: "Upload document", onClick: () => pickers.documentToLibrary.open() },
            menu: (entry) => [
              { icon: "upload", title: "New version…", onSelect: () => documents.newLibraryVersion(entry) },
              { icon: "download", title: "Download PDF", onSelect: () => documents.download(() => getDocumentPdf(entry.id), entry.name) },
              {
                icon: "download",
                title: originalTitle(typeOf(entry)),
                hidden: !hasOriginal(entry),
                onSelect: () => documents.downloadOriginal(() => getDocumentOriginal(entry.id), entry.name, typeOf(entry)),
              },
            ],
            duplicable: false,
          },
        }
      : {}),
    ...(mapLayersInLibrary
      ? {
          maplayers: {
            entries: mapLayerLibrary.entries,
            loading: mapLayerLibrary.loading,
            error: mapLayerLibrary.error,
            openIds: mapLayers.openIds,
            openWords: "On the map",
            openLabel: "Show",
            openingLabel: "Showing",
            // Show stays offered while a layer is on: it goes to the layer, wherever the map is.
            reopens: true,
            refresh: mapLayerLibrary.refresh,
            // Open switches it on and goes to it: a layer is drawn, not opened into the session.
            onOpen: async (entry) => mapLayers.show(mapLayers.layerOf(libraryLayerKey(entry.id))),
            onDelete: (entry) => mapLayerLibrary.remove(entry),
            onRenamed: () => mapLayerLibrary.refresh(),
            action: { icon: "upload", label: "Import map layer", onClick: () => pickers.maplayer.open() },
            menu: (entry) => [
              { icon: "eyeOff", title: "Switch off", onSelect: () => mapLayers.setOn(entry.data?.tiles?.sha256, false), hidden: !mapLayers.openIds.has(entry.id) },
              { icon: "download", title: "Download MBTiles", onSelect: () => mapLayers.download(mapLayers.layerOf(libraryLayerKey(entry.id)) ?? { name: entry.name, tiles: entry.data?.tiles }) },
            ],
            duplicable: false,
          },
        }
      : {}),
    ...(threatSets.canSave
      ? {
          threats: {
            entries: threatSets.savedSets,
            loading: threatSets.isLoadingSaved,
            error: threatSets.savedError,
            openIds: threatSets.openSavedIds,
            refresh: threatSets.fetchSavedSets,
            onOpen: async (entry) => {
              await threatSets.openSavedSet(entry);
              dock.show("threats");
            },
            onDelete: (entry) => threatSets.deleteSavedSet(entry),
            onRenamed: () => threatSets.pull(),
          },
        }
      : {}),
  };
  const recentLz = history.filter((entry) => !sessionLzIds.has(entry.id)).slice(0, 3);
  // In a pack, opening something from the Library adds a copy of it to the pack.
  const PACK_KIND = { lz: "lz", routes: "route", points: "pointset", threats: "threatset", documents: "document", maplayers: "maplayer" };
  const libraryView = inPack
    ? Object.fromEntries(
        Object.entries(librarySources).map(([tab, source]) => [
          tab,
          // An overlay never goes in a pack: it is this person's own, opened as it is anywhere else. A document is read wherever it is,
          // and a map layer drawn wherever it is: each is offered to the pack from its menu.
          tab === "documents" || tab === "maplayers"
            ? {
                ...source,
                openLabel: tab === "maplayers" ? "Show" : "Open",
                openingLabel: tab === "maplayers" ? "Showing" : "Opening",
                menu: (entry) => [
                  ...source.menu(entry),
                  { icon: "layers", title: `Add to ${packs.meta?.name ?? "the pack"}`, onSelect: () => packs.copyIn(PACK_KIND[tab], entry).catch((err) => toast({ tone: "error", message: err.message })), hidden: packs.readOnly },
                ],
              }
            : PACK_KIND[tab]
              ? { ...source, openIds: new Set(), onOpen: (entry) => packs.copyIn(PACK_KIND[tab], entry) }
              : { ...source, openLabel: "Open", openingLabel: "Opening" },
        ]),
      )
    : librarySources;

  // What is shown while a pack is open: its own route sets and point sets; the Library's stay loaded.
  const ofOpenPack = (localId) => Boolean(localId) && packLocalRef(localId)?.pack === packs.open;
  const shownFlots = inPack ? flotTools.flots.filter((f) => ofOpenPack(f.setId)) : flotTools.flots.filter((f) => !f.setId || !packLocalRef(f.setId));
  const shownPhaseLines = inPack
    ? phaseLineTools.phaseLines.filter((line) => ofOpenPack(line.setId))
    : phaseLineTools.phaseLines.filter((line) => !line.setId || !packLocalRef(line.setId));
  const shownSketches = inPack ? sketchedRoutes.filter((r) => ofOpenPack(r.setId)) : sketchedRoutes.filter((r) => !r.setId || !packLocalRef(r.setId));
  const shownImported = inPack ? [] : importedRoutes;
  // The legs of the routes shown that fly into and out of the LZ/PZ stand in for its own doghouses (lzLegs.js, the owner's of
  // 2026-11-26): those are not drawn while they do, and the slope tile, the LZ card and the brief go by the legs' courses.
  // Worked out from what is on the map each time, never written into the LZ/PZ.
  const lzLegsNow = useMemo(
    () => lzLegs(activeDiagram?.target, [...shownImported, ...shownSketches]),
    [activeDiagram?.target, shownImported, shownSketches],
  );
  const judgedFlightData = useMemo(() => flightDataWithLegs(flightData, lzLegsNow), [flightData, lzLegsNow]);
  const doghousesShown = useMemo(() => doghousesBesideLegs(doghouses, lzLegsNow), [doghouses, lzLegsNow]);

  // Undo and redo (feature/undo): the LZ/PZ showing and the route sets on the map, in this workspace.
  const undoControls = useUndo({
    sources: [
      activeDiagramId && {
        history: lzWorkspace.workspace.history?.[activeDiagramId],
        undo: () => lzWorkspace.undoDiagram(activeDiagramId),
        redo: () => lzWorkspace.redoDiagram(activeDiagramId),
      },
      ...Object.entries(sketchHistory)
        .filter(([key]) => (inPack ? ofOpenPack(key) : !packLocalRef(key)))
        .map(([key, history]) => ({ history, undo: () => undoSketch(key), redo: () => redoSketch(key) })),
      ...(inPack
        ? []
        : Object.entries(missionHistory).map(([fileId, history]) => ({
            history,
            undo: () => undoMission(fileId),
            redo: () => redoMission(fileId),
          }))),
    ],
    draft: isSketching
      ? { points: draftPoints.length, removeLast: removeLastDraftPoint }
      : isDrawingLZ
        ? { points: drawingPoints.length, removeLast: () => setDrawingPoints((prev) => prev.slice(0, -1)) }
        : null,
    lockedReason: packReadOnly ? "This Mission Pack is read-only." : null,
    keysOff: presenting || is3DOpen || surveysOpen,
    toast,
  });
  const shownPointSets = (inPack ? localPoints.pointSets.filter((set) => ofOpenPack(set.id)) : localPoints.pointSets.filter((set) => !packLocalRef(set.id)))
    .map((set) => (packLocalRef(set.id) ? { ...set, packItemId: packLocalRef(set.id).item } : set));
  // What the search fields can find by name: the sets here now and the person's Library (useLocalPoints fetches it once they go to search).
  // eslint-disable-next-line react-hooks/exhaustive-deps -- shownPointSets is made anew each render from these.
  const searchPoints = useMemo(() => searchablePoints(shownPointSets, localPoints.libraryPointSets), [localPoints.pointSets, localPoints.libraryPointSets, inPack, packs.open]);

  // The LZ/PZ panel in a pack lists every LZ/PZ in it; one not open here is drawn from the pack's copy.
  const lzCards = inPack
    ? packs.items
        .filter((item) => item.kind === "lz")
        .map((item) => lzWorkspace.workspace.diagramsById[packDiagramId(packs.open, item.uuid)] ?? { ...lzDiagramFromItem(packs.open, item), name: item.name })
    : diagrams;
  const packItemOf = (localId) => {
    const ref = packLocalRef(localId);
    return ref && ref.pack === packs.open ? packItemsByUuid.get(ref.item) ?? null : null;
  };
  // The Export menu's strip charts: the routes on the map, the LZ/PZs and threats on them, and the map layers switched on.
  const stripRoutes = [...shownImported, ...shownSketches].filter((route) => route.visible !== false);
  const stripsKind = feat.exports && feat.routes && {
    kind: "strips",
    icon: "route",
    title: "Strip charts",
    text: stripRoutes.some(routeReady) ? "The routes on the map as kneeboard strips · .pdf to print" : "No route with two named points is shown",
    disabled: !stripRoutes.some(routeReady),
  };
  // The Export menu's mission PDF: everything the map shows of the plan, on landscape pages with its tables.
  const pdfThreats = feat.threats ? threats.filter((t) => t.visible !== false) : [];
  const pdfLzs = lzCards.filter((d) => d?.target);
  const somethingPlanned = stripRoutes.length > 0 || shownFlots.length > 0 || shownPhaseLines.length > 0 || pdfThreats.length > 0
    || pdfLzs.length > 0 || shownPointSets.some((set) => set.visible !== false && set.points?.length > 0);
  const missionPdfKind = feat.exports && {
    kind: "missionPdf",
    icon: "file",
    title: "Mission PDF",
    text: somethingPlanned ? "Overview, pages at 1:50,000 or 1:100,000, nav logs and tables · .pdf" : "Nothing is planned on the map",
    disabled: !somethingPlanned,
  };
  const menuExportKinds = [
    ...exportKinds.filter((k) => k.kind === "overlay"),
    stripsKind,
    missionPdfKind,
    ...exportKinds.filter((k) => k.kind !== "overlay"),
  ].filter(Boolean);
  const selectCard = (id) => {
    if (lzWorkspace.workspace.diagramsById[id]) handleSelectDiagram(id);
    else if (packItemOf(id)) packs.packLz.openItem(packLocalRef(id).item);
  };

  // ⋯ > Export LZ card takes the sidebar's path on the active LZ/PZ (the export always works on that
  // one), so a card made active by it is exported once it is: its capture area, or one set around the
  // target first for the person to adjust. Exporting changes nothing, so a read-only pack can.
  const [cardExportFor, setCardExportFor] = useState(null);
  const exportCard = (id) => {
    setCardExportFor(id);
    if (id !== workspaceRef.current?.activeDiagramId) selectCard(id);
  };
  useEffect(() => {
    if (cardExportFor == null) return;
    const id = cardExportFor;
    setCardExportFor(null);
    if (id !== activeDiagramId || !canEditGraphics || isExporting) return;
    if (exportBox) {
      setIsExporting(true);
      return;
    }
    enableExportMode();
    toast({
      tone: "info",
      message: "Capture area set around the target. Move or resize it on the map, then export.",
      action: { label: "Export now", onClick: () => exportCard(id) },
    });
    // Only when asked: what is active and its capture area are read then.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [cardExportFor]);

  // A pack's route sets, as the Routes panel shows them.
  const packRouteSets = inPack
    ? packs.packRoutes.open.map((uuid) => {
        const item = packItemsByUuid.get(uuid);
        const measures = isPackMeasures(uuid);
        return {
          key: uuid,
          kind: "sketch",
          item,
          ...packSetOf(uuid),
          ...(measures ? { measures } : {}),
          pack: {
            finished: packs.readOnly,
            target: !measures && packRouteSetFor() === uuid,
            editedBy: item?.updated_by ?? null,
            editedAt: item?.updated_at ?? null,
          },
        };
      })
    : null;
  const routePanelSets = packRouteSets ?? routeSets;
  const routePanelState = inPack
    ? (key) => ({ name: packItemsByUuid.get(key)?.name ?? "ROUTES", link: null, dirty: false, savedAt: null, saving: false })
    : routeSaves.stateOf;

  // Who else has the pack open, once each.
  const packPeople = [];
  packs.others.forEach((person) => {
    if (!packPeople.some((p) => p.id === person.user_id)) packPeople.push({ id: person.user_id, name: person.name });
  });

  const lzUnsaved = diagrams.some((d) => d.status === "analyzed" && (d.savedId == null || d.dirty));
  const routesUnsaved = routeSets.some((set) => routeSaves.stateOf(set.key).dirty);
  const importCount = shownPointSets.length + (inPack ? 0 : routeSets.filter((set) => set.kind === "mission").length) + imports.threatFiles.length + overlayTools.overlays.length;
  const railItems = [
    ...(inPack
      ? [{ key: "pack", label: "Pack", icon: "layers", iconColor: "var(--pack)", dot: packs.newCount > 0 ? "pack" : null, dotLabel: "Changed since you looked" }]
      : []),
    { key: "lz", label: "LZ/PZ", icon: "hexagon", dot: !inPack && lzUnsaved ? "warn" : null, dotLabel: "Unsaved changes" },
    { key: "routes", label: "Routes", icon: "route", dot: !inPack && routesUnsaved ? "warn" : null, dotLabel: "Unsaved changes", hidden: !feat.routes },
    { key: "threats", label: "Threats", icon: "diamond", count: threats.length, hidden: !feat.threats },
    { key: "imports", label: "Imports", icon: "download", count: importCount },
  ];

  const sketchedPlan = {
    updateRoutePlan,
    updatePointPlanOverride,
    setPointClock: setSketchPointClock,
    updatePointName: updateSketchPointName,
    refreshRouteElevations,
    settlePointAltitude,
    applyForecastWinds,
    addPoint: addRoutePoint,
    removePoint: removeSketchPoint,
  };
  const importedPlan = {
    updateRoutePlan: updateImportedRoutePlan,
    updatePointPlanOverride: updateImportedPointOverride,
    setPointClock: setImportedPointClock,
    updatePointName: updateImportedPointName,
    refreshRouteElevations: refreshImportedElevations,
    settlePointAltitude: settleImportedPointAltitude,
    applyForecastWinds: applyImportedForecastWinds,
    // A mission's point splits the leg nearest it, in its file; AMPS's legs leave no way to take one out here.
    addPoint: (routeId, _after, { lat, lon, ...named }) => insertPoint(routeId, lat, lon, named),
    addsOnNearestLeg: true,
  };
  const localPointNames = shownPointSets.flatMap((set) =>
    set.points.map((p) => ({ name: p.name, lat: p.lat, lon: p.lon, elevationFt: p.elevationFt })),
  );
  // A read-only pack (finished, or a viewer) hands the map no edit handlers, so its layers offer no
  // drag, delete or edit at all, rather than one the pack refuses and silently puts back.
  const mapEdit = (handler) => (editable ? handler : undefined);

  // Ctrl/⌘ S saves what the dock is showing: the route set with unsaved changes when Routes is open,
  // else the active LZ/PZ. The browser's own "save page" never appears.
  useEffect(() => {
    const onKey = (event) => {
      if (!(event.ctrlKey || event.metaKey) || event.shiftKey || event.altKey || event.key.toLowerCase() !== "s") return;
      event.preventDefault();
      if (document.querySelector('[role="dialog"]')) return;
      if (inPack) {
        toast({ tone: "pack", message: "Everything in a pack is saved as you make it." });
        return;
      }
      if (dock.panel === "routes" && routeSets.length > 0) {
        const set = routeSets.find((candidate) => routeSaves.stateOf(candidate.key).dirty) ?? routeSets[0];
        routeSaves.save(set.key);
        return;
      }
      if (activeDiagramId) lzSaves.save(activeDiagramId);
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });

  const closingState = closingSet ? routeSaves.stateOf(closingSet.key) : null;

  // The pack panel has nothing to show outside a pack.
  useEffect(() => {
    if (!inPack && dock.panel === "pack") dock.show("lz");
  }, [inPack, dock]);

  // The search: in the top bar on a wide window, the top of the screen on a phone (PhoneBar).
  const search = (
    <TopBarSearch
      value={gridInput}
      onChange={setGridInput}
      onChoose={chooseTarget}
      onShare={(choice) => setShareGrid({ mgrs: choice.mgrs, lat: choice.lat, lon: choice.lon, label: choice.label })}
      near={targetNear}
      searchPlaces={feat.place_search ? searchPlaces : null}
      localPoints={searchPoints}
      onSearchStart={localPoints.askForLibraryPoints}
      phone={isMobile}
    />
  );

  return (
    // Files dropped anywhere in the window are imported (the bar and its open search lie over the map), but not while a brief is presented.
    <div className={`app-container${presenting ? " app-container--presenting" : ""}`} {...(presenting ? IGNORE_DROPS : imports.dragProps)}>
      {/* A phone's top: the search across the screen, and the button for the menu the top bar is put away in. */}
      {isMobile && !presenting && (
        <PhoneBar
          search={search}
          menuOpen={phoneFrame.menuOpen}
          onToggleMenu={phoneFrame.toggleMenu}
          onSearchStart={phoneFrame.closeMenu}
          pack={packs.topPack}
          packStatus={packs.topStatus ?? "live"}
        />
      )}
      <div className="phone-frame__status" aria-live="polite">{isMobile ? phoneFrame.status : ""}</div>
      {/* Across the whole window, over the control panel and the map alike (the dock and the panel sit under it). */}
      <TopBar
        undo={undoControls}
        user={user}
        isAdmin={Boolean(user?.is_admin)}
        onOpenSurveys={user?.is_admin || feat.lz_surveys ? () => setSurveysOpen(true) : undefined}
        onSignOut={signOut}
        onOpenLibrary={() => openLibrary("lz")}
        searchSlot={isMobile ? null : search}
        phone={isMobile ? { open: phoneFrame.menuOpen, onDone: phoneFrame.closeMenu } : null}
        briefSlot={feat.mission_brief ? (
          <BriefMenu packName={inPack ? packs.meta?.name ?? "the pack" : null} summary={brief.summary} onGenerate={() => setBriefOpen(true)} onPresent={presentBrief} />
        ) : null}
        onImport={(kind) => pickers[kind]?.open()}
        canImport={{
          msnx: feat.msnx_import && !inPack,
          ths: feat.threats,
          routefile: feat.routes,
          // Into the Library, or the open pack for an editor (documentRules says the same of a file dropped on the map); not offered
          // at all to an account without documents.
          document: feat.documents ? feat.cloud_save || (inPack && !packs.readOnly) : undefined,
          // The same places as a document: the Library (with cloud save) or the open pack for an editor (mapLayerRules).
          maplayer: feat.map_layers ? feat.cloud_save || (inPack && !packs.readOnly) : undefined,
        }}
        exportKinds={menuExportKinds}
        onExport={(kind) => (kind === "overlay"
          ? setShowOverlay(true)
          : kind === "strips"
            ? setShowStrips(true)
            : kind === "missionPdf"
              ? setShowMissionPdf(true)
              : setShowThreatExport({ setId: null }))}
        pack={packs.topPack}
        packStatus={packs.topStatus ?? "live"}
        people={packPeople}
        switcher={workspaceSwitcher}
        renderSwitcher={
          feat.mission_packs
            ? ({ open, close, anchorRef }) => (
                <WorkspaceSwitcher
                  open={open}
                  onClose={close}
                  anchorRef={anchorRef}
                  onOpen={packs.home.refresh}
                  current={packs.open}
                  here={packPeople.length}
                  packs={packs.home.packs}
                  invites={packs.home.invites}
                  teams={packs.home.teams}
                  library={{
                    lz: history.length,
                    routes: savedRoutes.length,
                    points: localPoints.savedPointSets.length,
                    threats: threatSets.canSave ? threatSets.savedSets.length : undefined,
                    unsaved: inPack ? packs.parkedUnsaved : diagrams.filter((d) => d.status === "analyzed" && (d.savedId == null || d.dirty)).length,
                  }}
                  onPick={(...args) => {
                    phoneFrame.closeMenu();
                    return packs.openPack(...args);
                  }}
                  onNewPack={(...args) => {
                    phoneFrame.closeMenu();
                    return packs.newPack(...args);
                  }}
                  onManageTeams={(...args) => {
                    phoneFrame.closeMenu();
                    return packs.manageTeams(...args);
                  }}
                  onAccept={(invite) => packs.answerInvite(invite, true)}
                  onDecline={(invite) => packs.answerInvite(invite, false)}
                />
              )
            : undefined
        }
        onOpenMenu={isMobile ? () => setIsMobileMenuOpen(true) : undefined}
      />
      <div
        className={`sidebar ${isMobileMenuOpen ? "mobile-open" : ""} ${
          sidebarCompact ? "sidebar-compact" : ""
        }`}
        // On a phone it is a full-screen menu, off the screen until opened: out of the keyboard's and a screen reader's reach too.
        inert={isMobile && !isMobileMenuOpen}
      >
        <div className="sidebar-header">
          <button
            className="close-menu-btn mobile-only"
            onClick={() => setIsMobileMenuOpen(false)}
          >
            ✕
          </button>
        </div>
        <Controls
          features={feat}
          aircraftProfiles={aircraftProfiles}
          activeAircraftProfile={activeProfile}
          onSelectAircraft={selectProfile}
          onManageAircraft={() => setIsAircraftModalOpen(true)}
          isSketching={isSketching}
          toggleRouteSketch={toggleRouteSketch}
          addHelo={addHelo}
          showHeatmap={showHeatmap}
          setShowHeatmap={setShowHeatmap}
          slopeOpacity={slopeOpacity}
          setSlopeOpacity={setSlopeOpacity}
          terrainData={terrainData}
          addGoAround={addGoAround}
          targetLocation={targetLocation}
          detectedLZ={detectedLZ}
          addPZMarker={addPZMarker}
          addUnit={addUnit}
          onOpenUnitBuilder={() => setShowUnitBuilder(true)}
          setLoading={setLoading}
          showLZOutline={showLZOutline}
          setShowLZOutline={setShowLZOutline}
          addSector={addSectorOfFire}
          isDrawingBackstop={backstopTools.isDrawing}
          onToggleBackstop={toggleBackstopDrawing}
          isDrawingFlot={flotTools.isDrawing}
          onToggleFlot={toggleFlotDrawing}
          isDrawingPhaseLine={phaseLineTools.isDrawing}
          onTogglePhaseLine={togglePhaseLineDrawing}
          canDrawLines={editable}
          exportBox={exportBox}
          enableExportMode={enableExportMode}
          setIsExporting={setIsExporting}
          setExportProgress={setExportProgress}
          isExporting={isExporting}
          exportProgress={exportProgress}
          setLatLong={setLatLong}
          setGridElevation={setGridElevation}
          mapData={{
            ...mapData,
            elevation: gridElevation,
          }}
          isMobileMenuOpen={isMobileMenuOpen}
          closeMobileMenu={() => setIsMobileMenuOpen(false)}
          isDrawingLZ={isDrawingLZ}
          toggleDrawingMode={toggleDrawingMode}
          performTerrainAnalysis={performTerrainAnalysis}
          setActiveNotams={setActiveNotams}
          winds={winds}
          loadingWeather={loadingWeather}
          landingHdg={judgedFlightData.landing_hdg}
          landingLeg={lzLegsNow.landing}
          canAnalyze={canAnalyze && editable}
          canDrawBoundary={hasActiveTarget && editable}
          canUseDiagramTools={canEditGraphics && editable}
          canSaveDiagram={canEditGraphics && editable}
          canExport={canEditGraphics}
          diagramStatus={diagramStatus}
          diagramReadinessText={diagramReadinessText}
          compact={sidebarCompact}
        />
      </div>
      {!isMobile && (
        <SidebarCollapseToggle
          collapsed={sidebarCollapsed}
          onToggle={() => setSidebarCollapsed((v) => !v)}
          width={sidebarWidth}
        />
      )}
      {presenting && (
        <>
          <SandtableBar sandtable={sandtable} place={inPack ? packs.meta?.name ?? "The pack" : "This session"} />
          <SandtableSteps sandtable={sandtable} />
        </>
      )}
      <div className="map-area">
        <div
          ref={shellMapRef}
          className={`shell-map${dock.collapsed ? " shell-map--dock-collapsed" : ""}${inPack && packs.meta?.status === "finished" ? " shell-map--banner" : ""}${phoneFrame.hidden ? " shell-map--bare" : ""}`}
        >
        <MapZoom map={map} />
        {/* A phone's crosshair: the middle of the map that shows, where Set Target puts the target (phoneFrame.css). */}
        <div className="map-crosshair" aria-hidden="true">
          <svg viewBox="0 0 44 44" fill="none" stroke="#ffffff" strokeWidth="1.6" strokeLinecap="round">
            <path d="M22 3v13M22 28v13M3 22h13M28 22h13" />
            <circle cx="22" cy="22" r="1.2" fill="#ffffff" stroke="none" />
          </svg>
        </div>
        {inPack && packs.meta?.status === "finished" && (
          <FinishedBanner
            pack={packs.meta}
            isOwner={packs.role === "owner"}
            onSaveCopy={packItemOf(activeDiagramId) ? () => packs.actions.saveCopy(packItemOf(activeDiagramId)) : undefined}
            onDuplicate={packs.actions.duplicate}
            onReopen={packs.actions.reopen}
          />
        )}
        <MapStyleSwitcher
          mapStyle={mapStyle}
          setMapStyle={setMapStyle}
          showMgrsGrid={showMgrsGrid}
          setShowMgrsGrid={setShowMgrsGrid}
          showRouteDoghouses={showRouteDoghouses}
          setShowRouteDoghouses={feat.routes ? setShowRouteDoghouses : undefined}
          showRouteTicks={showRouteTicks}
          setShowRouteTicks={feat.routes ? setShowRouteTicks : undefined}
          routeTickInterval={routeTickInterval}
          setRouteTickInterval={feat.routes ? setRouteTickInterval : undefined}
          vfrCharts={vfrCharts}
          overlays={overlayTools.overlays}
          onToggleOverlay={overlayTools.toggle}
          mapLayers={drawsMapLayers ? mapLayers : undefined}
        />
        {isMobile && (
          <MobileQuickAccess
            undo={undoControls}
            features={feat}
            hasTarget={hasActiveTarget}
            analyzed={canEditGraphics}
            editable={editable}
            isDrawingLZ={isDrawingLZ}
            isSketching={isSketching}
            isDrawingBackstop={backstopTools.isDrawing}
            isDrawingFlot={flotTools.isDrawing}
            isDrawingPhaseLine={phaseLineTools.isDrawing}
            onStartFlot={startFlotDrawing}
            onStartPhaseLine={startPhaseLineDrawing}
            mapHeight={mapHeight}
            folded={phoneFrame.toolsFolded}
            onToggleFolded={phoneFrame.toggleTools}
            hidden={phoneFrame.hidden}
            onSetTarget={setTargetAtCrosshair}
            toggleRouteSketch={toggleRouteSketch}
            onAnalyze={performTerrainAnalysis}
            onToggleDrawing={togglePhoneDrawing}
            addHelo={addHelo}
            addPZMarker={addPZMarker}
            addSector={addSectorOfFire}
            onToggleBackstop={toggleBackstopDrawing}
            addUnit={addUnit}
            onOpenUnitBuilder={() => setShowUnitBuilder(true)}
            addGoAround={addGoAround}
            canExport={canEditGraphics}
            enableExportMode={enableExportMode}
            onDownloadClick={() => setIsExporting(true)}
            exportBox={exportBox}
            isExporting={isExporting}
            exportProgress={exportProgress}
          />
        )}
        {flotTools.isDrawing && (
          <BackstopDrawBar
            title="Drawing the FLOT."
            hint="Click the map along the line, in order."
            points={flotTools.draftPoints.length}
            onUndo={flotTools.undoDraftPoint}
            onCancel={flotTools.cancelDrawing}
            onFinish={finishFlotDrawing}
          />
        )}
        {phaseLineTools.isDrawing && (
          <BackstopDrawBar
            title="Drawing a phase line."
            hint="Click the map along the line, in order."
            points={phaseLineTools.draftPoints.length}
            onUndo={phaseLineTools.undoDraftPoint}
            onCancel={phaseLineTools.cancelDrawing}
            onFinish={finishPhaseLineDrawing}
          />
        )}
        {backstopTools.isDrawing && (
          <BackstopDrawBar
            points={backstopTools.draftPoints.length}
            onUndo={backstopTools.undoDraftPoint}
            onCancel={backstopTools.cancelDrawing}
            onFinish={backstopTools.finishDrawing}
          />
        )}
        <MapView
          backstops={backstopTools.backstops}
          updateBackstop={mapEdit(backstopTools.updateBackstop)}
          onBackstopContextMenu={(id, x, y) => setContextMenu({ type: "backstop", id, x, y })}
          isDrawingBackstop={backstopTools.isDrawing}
          backstopDraftPoints={backstopTools.draftPoints}
          addBackstopDraftPoint={backstopTools.addDraftPoint}
          flots={shownFlots}
          updateFlot={mapEdit(flotTools.updateFlot)}
          onFlotContextMenu={(id, x, y) => setContextMenu({ type: "flot", id, x, y })}
          isDrawingFlot={flotTools.isDrawing}
          flotDraftPoints={flotTools.draftPoints}
          addFlotDraftPoint={flotTools.addDraftPoint}
          phaseLines={shownPhaseLines}
          updatePhaseLine={mapEdit(phaseLineTools.updatePhaseLine)}
          onPhaseLineContextMenu={(id, x, y) => setContextMenu({ type: "phaseLine", id, x, y })}
          isDrawingPhaseLine={phaseLineTools.isDrawing}
          phaseLineDraftPoints={phaseLineTools.draftPoints}
          addPhaseLineDraftPoint={phaseLineTools.addDraftPoint}
          flyTo={flyTo}
          importedRoutes={shownImported}
          onUpdateMsnxPointPosition={mapEdit(updatePointPosition)}
          onInsertMsnxPoint={mapEdit(handleInsertPointContextMenu)}
          sketchedRoutes={shownSketches}
          onUpdateSketchPointPosition={mapEdit(updateSketchPointPosition)}
          onSketchPointContextMenu={mapEdit(handleSketchPointContextMenu)}
          isSketchingRoute={isSketching}
          addDraftPoint={addDraftPoint}
          onDraftPointContextMenu={handleDraftPointContextMenu}
          draftPoints={draftPoints}
          activeDiagramId={activeDiagramId}
          targetLocation={targetLocation}
          mapData={mapData}
          detectedLZ={detectedLZ}
          lzMeasurements={activeGraphics.measurements}
          onLzMeasureChange={mapEdit(setLzMeasure)}
          assets={helicopters}
          updateAsset={mapEdit(updateHelicopter)}
          deleteAsset={mapEdit(deleteHelicopter)}
          aircraftProfiles={aircraftProfiles}
          activeAircraftProfile={activeProfile}
          showHeatmap={showHeatmap}
          slopeOpacity={slopeOpacity}
          terrainData={terrainData}
          doghouses={doghousesShown}
          updateDoghouse={mapEdit(updateDoghouse)}
          goArounds={goAround}
          updateGoAround={mapEdit(updateGoAround)}
          deleteGoAround={mapEdit(deleteGoAround)}
          updatePZMarker={mapEdit(updatePZMarker)}
          deletePZMarker={mapEdit(deletePZMarker)}
          pzMarkers={pzMarker}
          units={units}
          onEditUnit={mapEdit(setEditingUnit)}
          updateUnitPosition={mapEdit(updateUnitPosition)}
          showLZOutline={showLZOutline}
          deleteUnit={mapEdit(deleteUnit)}
          sectors={sectorsOfFire}
          updateSectorPoint={mapEdit(updateSectorOfFirePoint)}
          moveSector={mapEdit(moveSectorOfFire)}
          deleteSector={mapEdit(deleteSectorOfFire)}
          exportBox={exportBox}
          updateExportBox={updateExportBox}
          deleteExportBox={deleteExportBox}
          isExporting={isExporting}
          onExportComplete={handleExportComplete}
          setExportProgress={setExportProgress}
          setExportBox={setCaptureArea}
          setIsExporting={setIsExporting}
          isDrawingLZ={isDrawingLZ}
          drawingPoints={drawingPoints}
          setDrawingPoints={setDrawingPoints}
          customLZ={customLZ}
          handleMapRightClick={handleMapRightClick}
          // The drawn LZ's own menu deletes or re-analyzes it; read-only, the map's menu opens there instead.
          handleLZRightClick={editable ? handleLZRightClick : handleMapRightClick}
          setContextMenu={setContextMenu}
          mapStyle={mapStyle}
          vfrCharts={vfrCharts}
          showMgrsGrid={showMgrsGrid}
          showRouteDoghouses={showRouteDoghouses}
          showRouteTicks={showRouteTicks}
          routeTickInterval={routeTickInterval}
          mapOverlays={overlayTools.overlays}
          overlayFit={overlayTools.fit}
          importedLayers={drawsMapLayers ? mapLayers : null}
          localPointSets={shownPointSets}
          onAddLocalPointToRoute={mapEdit(handleAddLocalPointToRoute)}
          threats={threats}
          onThreatMove={packReadOnly ? undefined : moveThreat}
          onThreatEdit={packReadOnly ? undefined : beginEditThreat}
          onMapMove={setMapCenter}
          onMap={setMap}
          frameTap={isMobile ? phoneFrame : null}
          presence={inPack ? packs.others : undefined}
          onPoint={inPack ? packs.pointAt : undefined}
          presentation={presenting ? sandtable.presentation : null}
          lzShown={!showOverlay}
        />
        {presenting && <SandtableStage sandtable={sandtable} />}

        <div className="alert-queue">
          {proximityAlerts.map((alert) => (
            <div key={alert.id} className="proximity-alert">
              ⚠️ {alert.message}
            </div>
          ))}
        </div>
        {imports.overlay}
        </div>

        <Dock items={railItems} dock={dock} away={phoneFrame.hidden}>
          {dock.panel === "pack" && inPack && packs.meta && (
            <PackPanel
              pack={packs.meta}
              members={packs.session?.members ?? []}
              audience={packs.packForPanels?.memberCount}
              items={feat.threats ? packs.items : packs.items.filter((item) => item.kind !== "threatset")}
              // A map layer is "open" while this browser draws it.
              openIds={new Set([...packs.openIds, ...packs.items.filter((item) => item.kind === "maplayer" && mapLayers.shownKeys.has(packLayerKey(packs.open, item.uuid))).map((item) => item.uuid)])}
              people={packs.others}
              me={user?.id}
              newSince={packs.seen.newSince}
              readOnly={packs.readOnly}
              // Every member reads a pack's documents; uploading one, or a new version, needs the feature (§9.3).
              actions={{
                ...packs.actions,
                ...(feat.documents ? { uploadDocument: pickers.document.open } : { newVersion: undefined }),
                // A map layer is drawn, not opened: Open switches it on and goes to it, Close switches it off in this browser.
                open: (item) => (item.kind === "maplayer" ? mapLayers.show(packLayerOf(item)) : packs.actions.open(item)),
                close: (item) => (item.kind === "maplayer" ? item.data?.tiles?.sha256 && mapLayers.setOn(item.data.tiles.sha256, false) : packs.actions.close(item)),
                downloadLayer: (item) => mapLayers.download(packLayerOf(item) ?? { name: item.name, tiles: item.data?.tiles }),
              }}
              tab={packs.panelTab}
              setTab={packs.setPanelTab}
              dropped={packs.dropped}
              onKeepDropped={packs.keepDropped}
              status={packs.status}
              onCollapse={() => dock.setCollapsed(true)}
            />
          )}
          {dock.panel === "pack" && inPack && !packs.meta && (
            <>
              <PanelHead title={packs.topPack?.name ?? "Pack"} subtitle={packs.status === "error" ? "Cannot reach the pack" : "Opening…"} onCollapse={() => dock.setCollapsed(true)} />
              <div className="shell-dock__body">
                <div className="shell-empty">
                  {packs.status === "error" ? "The pack could not be opened. Check the connection; it is tried again by itself." : "Opening the pack…"}
                </div>
              </div>
            </>
          )}
          {dock.panel === "lz" && (
            <LzPanel
              diagrams={lzCards}
              activeDiagramId={activeDiagramId}
              savedAt={lzSaves.savedAt}
              savingId={lzSaves.savingId}
              recent={feat.cloud_save && !inPack ? recentLz : []}
              pack={inPack ? packs.packForPanels : null}
              itemInfo={inPack ? packs.itemInfo : undefined}
              presence={inPack ? packs.presenceOn : undefined}
              onSelect={selectCard}
              onSave={(id, options) => (inPack ? packItemOf(id) && packs.actions.saveCopy(packItemOf(id)) : lzSaves.save(id, options))}
              onSaveAs={(id) => (inPack ? packItemOf(id) && packs.actions.saveCopy(packItemOf(id)) : lzSaves.saveAs(id))}
              onRename={(id, name) => lzWorkspace.setDiagramName(name, id)}
              onClose={(id) => (inPack ? packItemOf(id) && packs.actions.close(packItemOf(id)) : lzSaves.close(id))}
              onAddToPack={
                feat.mission_packs && !inPack
                  ? (id) => {
                      const diagram = lzWorkspace.workspace.diagramsById[id];
                      const entry = history.find((e) => e.id === diagram?.savedId) ?? { id: diagram?.savedId, name: diagram?.name };
                      if (entry.id != null) packs.addToPack("lz", entry);
                    }
                  : undefined
              }
              onView3D={(id) => {
                // The 3D window always shows the active LZ, so a card's 3D button makes its LZ active first.
                if (id && id !== activeDiagramId) handleSelectDiagram(id);
                setIs3DOpen(true);
              }}
              onOpenRecent={(entry) =>
                openSavedLz(entry).catch((err) => toast({ tone: "error", message: `“${entry.name}” could not be opened: ${err.message}` }))
              }
              onBrowseAll={() => openLibrary("lz")}
              onExportCard={feat.exports ? exportCard : undefined}
              onShareGrid={shareDiagramGrid}
              onCollapse={() => dock.setCollapsed(true)}
            />
          )}
          {dock.panel === "routes" && (
            <RoutesDockPanel
              sets={routePanelSets}
              stateOf={routePanelState}
              pack={inPack ? packs.packForPanels : null}
              threatCount={feat.threats ? threats.length : 0}
              actions={{
                save: (set) => routeSaves.save(set.key),
                saveAs: (set) => (set.pack ? set.item && packs.actions.saveCopy(set.item) : routeSaves.saveAs(set.key)),
                rename: (set, name) => (set.pack ? packs.packRoutes.renameSet(set.key, name) : routeSaves.rename(set.key, name)),
                close: (set) => (set.pack ? set.item && packs.actions.close(set.item) : closeRouteSet(set)),
                sketchInto: (set) => {
                  if (set.pack) setPackRouteTarget(set.key);
                  else setSketchTarget(set.key === SKETCHES ? null : set.key);
                  if (!isSketching) beginRouteSketch();
                },
                // Arranging routes is editing them: none of it in a read-only pack, or without the routes feature.
                ...(feat.routes && editable
                  ? {
                      newSet: askNewRouteSet,
                      moveRoute: moveRouteToSet,
                      combineRoutes: combineRoutesOfSet,
                      recolor: (set, id, color) => (set.kind === "mission" ? setRouteColor(id, color) : setSketchRouteColor(id, color, setIdOfRouteSet(set))),
                    }
                  : {}),
                addToPack:
                  feat.mission_packs && !inPack ? (set, link) => link && packs.addToPack("route", { id: link.id, name: link.name }) : undefined,
                export: (set, { withThreats }) => exportRouteSet(set, withThreats),
                share: (route) => setForeFlightShare({ route }),
                // Every route of the set, hidden on the map or not; its FLOTs are in no export.
                shareSet: (set, name) => setForeFlightShare({ set: { name, routes: set.routes } }),
                // A route is the set's: another set may hold a route of the same id (a pack with a record copied in twice).
                toggleVisibility: (set, id) => (set.kind === "mission" ? toggleRouteVisibility(id) : toggleSketchVisibility(id, setIdOfRouteSet(set))),
                removeRoute: (set, id) => (set.kind === "mission" ? removeRoute(id) : removeSketchRoute(id, setIdOfRouteSet(set))),
                flipFlot: flotTools.flipFlot,
                removeFlot: flotTools.deleteFlot,
                renamePhaseLine: askPhaseLineName,
                removePhaseLine: phaseLineTools.deletePhaseLine,
                keepLinesOnTheirOwn: editable ? keepLinesOnTheirOwn : undefined,
              }}
              plan={(set) => (set.kind === "mission" ? importedPlan : sketchedPlan)}
              localPointNames={localPointNames}
              pointSearch={{
                near: targetNear,
                searchPlaces: feat.place_search ? searchPlaces : null,
                localPoints: searchPoints,
                onSearchStart: localPoints.askForLibraryPoints,
              }}
              sketch={{
                active: isSketching,
                name: `ROUTE ${sketchedRoutes.length + 1}`,
                points: draftPoints.length,
                enabled: feat.routes && editable,
                onStart: beginRouteSketch,
                onCancel: cancelSketch,
                onFinish: toggleRouteSketch,
              }}
              onImportMsnx={pickers.msnx.open}
              canImportMsnx={feat.msnx_import}
              onCollapse={() => dock.setCollapsed(true)}
            />
          )}
          {dock.panel === "threats" && (
            <ThreatsDockPanel
              threats={threats}
              onAdd={() => beginAddThreat(mapCenter[0], mapCenter[1])}
              onImport={pickers.ths.open}
              onEdit={beginEditThreat}
              onRemove={removeThreat}
              onRemoveAll={threatSets.removeAllThreats}
              sets={threatSets.sets}
              activeId={threatSets.activeId}
              saveStates={threatSets.saveStates}
              canSave={threatSets.canSave}
              pack={inPack ? { name: packs.meta?.name ?? "the pack", readOnly: packs.readOnly } : null}
              onRenameSet={inPack ? (id, name) => packs.packThreats.renameSet(packLocalRef(id).item, name) : threatSets.renameSet}
              onCloseSet={inPack ? (id) => packItemOf(id) && packs.actions.close(packItemOf(id)) : threatSets.closeSet}
              onMakeActive={threatSets.setActiveSet}
              onToggleVisibility={toggleThreatVisibility}
              onExportThs={(setId) =>
                Promise.resolve(exportThsFile(threatFileName(setId), { setId })).catch((err) => toast({ tone: "error", message: `The .ths could not be made: ${err.message}` }))
              }
              onExportKmz={(setId) => setShowThreatExport({ setId })}
              onCollapse={() => dock.setCollapsed(true)}
            />
          )}
          {dock.panel === "imports" && (
            <ImportsPanel
              pointSets={shownPointSets}
              pack={inPack ? packs.packForPanels : null}
              missions={(inPack ? [] : routeSets)
                .filter((set) => set.kind === "mission")
                .map((set) => ({ key: set.key, fileName: set.fileName, summary: setSummary(set.routes), saved: Boolean(routeSaves.stateOf(set.key).link) }))}
              threatFiles={imports.threatFiles}
              threatsSaved={threatSets.canSave}
              onImport={pickers.any.open}
              onTogglePoints={localPoints.togglePointSetVisibility}
              canEditPoints={!packReadOnly}
              canExportPoints={Boolean(feat.exports)}
              onNewPoint={(setId, group) => setPointAsk({ setId, group })}
              onEditPoint={(set, point) => setPointAsk({ setId: set.id, point })}
              onRemovePoint={(set, point) => setPointRemoval({ set, point })}
              onExportPoints={exportPoints}
              onRenamePoints={localPoints.renamePointSet}
              layerUploads={
                mapLayers.uploads.length > 0 ? (
                  <MapLayerUploads uploads={mapLayers.uploads} onRetry={mapLayers.retryUpload} onDismiss={mapLayers.dismissUpload} />
                ) : null
              }
              overlays={overlayTools.overlays}
              onToggleOverlay={overlayTools.toggle}
              onSaveOverlay={feat.cloud_save ? saveOverlay : undefined}
              onZoomOverlay={overlayTools.zoomTo}
              onRemoveOverlay={overlayTools.remove}
              onSavePoints={
                feat.cloud_save
                  ? (set) =>
                      localPoints
                        .savePointSet(set)
                        .then(() => toast({ message: `Saved “${set.name}” to your Library`, action: { label: "Open Library", onClick: () => openLibrary("points") } }))
                        .catch((err) => toast({ tone: "error", message: `“${set.name}” could not be saved: ${err.message}` }))
                  : undefined
              }
              onRemovePoints={(id) => {
                const item = packItemOf(id);
                if (item) packs.actions.close(item);
                else localPoints.removePointSet(id);
              }}
              onOpenRoutes={() => dock.show("routes")}
              onOpenThreats={() => dock.show("threats")}
              onCollapse={() => dock.setCollapsed(true)}
            />
          )}
        </Dock>
      </div>

      {shareGrid && <ShareGridDialog place={shareGrid} onClose={() => setShareGrid(null)} />}

      {/* GLOBAL CONTEXT MENU */}
      {contextMenu && (
        <div
          className="ctx-menu"
          style={{
            position: "fixed",
            // Clamp to the viewport so the menu never spills off a screen edge
            // (especially on phones, where a tap near the right/bottom would
            // otherwise push it out of view).
            // 214: the grid on one line with its share button beside it.
            left: Math.max(8, Math.min(contextMenu.x, window.innerWidth - 214)),
            top: Math.max(8, Math.min(contextMenu.y, window.innerHeight - 340)),
            zIndex: 99999,
          }}
        >
          {contextMenu.type === "map" ? (
            <>
              <div className="ctx-title-row">
                <CopyGridTitle grid={clickedGrid} onCopied={() => setContextMenu(null)} />
                {toMgrs(contextMenu.lat, contextMenu.lon) && (
                  <button
                    type="button"
                    className="ctx-title-share"
                    aria-label={`Share grid ${clickedGrid}`}
                    title="Share grid"
                    onClick={() => {
                      shareAt(contextMenu.lat, contextMenu.lon);
                      setContextMenu(null);
                    }}
                  >
                    <Icon name="share" size={14} />
                  </button>
                )}
              </div>
              <button
                className="ctx-btn ctx-btn--success"
                onClick={handleSetAsTarget}
              >
                Set as Target
              </button>
              {!packReadOnly && (
                <button
                  className="ctx-btn"
                  onClick={() => {
                    setPointAsk({ at: { lat: contextMenu.lat, lon: contextMenu.lon } });
                    setContextMenu(null);
                  }}
                >
                  Add Local Point Here
                </button>
              )}
              <button
                className="ctx-btn ctx-btn--danger"
                onClick={handleAddThreatHere}
              >
                Add Threat Here
              </button>
            </>
          ) : contextMenu.type === "flot" ? (
            <>
              <button
                className="ctx-btn"
                onClick={() => {
                  flotTools.flipFlot(contextMenu.id);
                  setContextMenu(null);
                }}
              >
                Flip the scallops
              </button>
              <button
                className="ctx-btn ctx-btn--danger"
                onClick={() => {
                  flotTools.deleteFlot(contextMenu.id);
                  setContextMenu(null);
                }}
              >
                Delete FLOT
              </button>
            </>
          ) : contextMenu.type === "phaseLine" ? (
            <>
              <button className="ctx-btn" onClick={() => askPhaseLineName(contextMenu.id)}>
                Rename…
              </button>
              <button
                className="ctx-btn ctx-btn--danger"
                onClick={() => {
                  phaseLineTools.deletePhaseLine(contextMenu.id);
                  setContextMenu(null);
                }}
              >
                Delete phase line
              </button>
            </>
          ) : contextMenu.type === "backstop" ? (
            <button
              className="ctx-btn ctx-btn--danger"
              onClick={() => {
                backstopTools.deleteBackstop(contextMenu.id);
                setContextMenu(null);
              }}
            >
              Delete backstop
            </button>
          ) : contextMenu.type === "lz" ? (
            // --- THE LZ CONTEXT MENU ---
            <>
              <div className="ctx-title-row">
                <CopyGridTitle grid={clickedGrid} onCopied={() => setContextMenu(null)} />
                {toMgrs(contextMenu.lat, contextMenu.lon) && (
                  <button
                    type="button"
                    className="ctx-title-share"
                    aria-label={`Share grid ${clickedGrid}`}
                    title="Share grid"
                    onClick={() => {
                      shareAt(contextMenu.lat, contextMenu.lon);
                      setContextMenu(null);
                    }}
                  >
                    <Icon name="share" size={14} />
                  </button>
                )}
              </div>
              <button
                className="ctx-btn ctx-btn--success"
                onClick={handleSetAsTarget}
              >
                Set as Target
              </button>

              <hr className="ctx-divider" />

              <button
                className="ctx-btn ctx-btn--primary"
                onClick={performTerrainAnalysis}
                disabled={!canAnalyze}
                title={
                  !canAnalyze
                    ? "Set a target on the map before analyzing the LZ/PZ."
                    : ""
                }
              >
                Analyze LZ
              </button>

              <button
                className="ctx-btn ctx-btn--danger"
                onClick={() => {
                  setDrawnLZ(null);
                  setDrawingPoints([]);
                  setContextMenu(null);
                }}
              >
                ✕ Delete LZ
              </button>
            </>
          ) : contextMenu.type === "draft-point" ? (
            // --- DRAW-MODE POINT DESIGNATION MENU ---
            <>
              <div className="ctx-label">Add point here as:</div>
              {[
                { label: "● Checkpoint (Turn)", ptType: "turn" },
                { label: "■ RP / IP", ptType: "ip" },
                { label: "▲ LZ / PZ (Target)", ptType: "target" },
              ].map((opt) => (
                <button
                  key={opt.label}
                  className="ctx-btn ctx-btn--primary"
                  onClick={() => handleAddDesignatedDraftPoint(opt.ptType)}
                >
                  {opt.label}
                </button>
              ))}
              <button
                className="ctx-btn"
                onClick={() => {
                  addDraftPoint(contextMenu.lat, contextMenu.lon);
                  setContextMenu(null);
                }}
              >
                · Shaping point
              </button>
              <button
                className="ctx-btn ctx-btn--ghost"
                onClick={() => setContextMenu(null)}
              >
                Cancel
              </button>
            </>
          ) : contextMenu.type === "route-line" ? (
            // --- ROUTE LINE CONTEXT MENU ---
            <>
              <button
                className="ctx-btn ctx-btn--success"
                onClick={handleInsertPointConfirm}
              >
                + Add point here
              </button>
              {isSketchRoute(contextMenu.routeId) && (
                <button className="ctx-btn ctx-btn--primary" onClick={handleInsertCheckpoint}>
                  ● Add checkpoint here
                </button>
              )}
              <button
                className="ctx-btn ctx-btn--ghost"
                onClick={() => setContextMenu(null)}
              >
                Cancel
              </button>
            </>
          ) : (
            // --- SKETCHED POINT DESIGNATION MENU ---
            <>
              <div className="ctx-label">Designate point as:</div>
              {[
                { label: "● Checkpoint (Turn)", kind: "amps", ptType: "turn" },
                { label: "■ RP / IP", kind: "amps", ptType: "ip" },
                { label: "▲ LZ / PZ (Target)", kind: "amps", ptType: "target" },
                { label: "· Shaping point", kind: "shaping", ptType: null },
              ].map((opt) => (
                <button
                  key={opt.label}
                  className={
                    opt.kind === "amps" ? "ctx-btn ctx-btn--primary" : "ctx-btn"
                  }
                  onClick={() => handleDesignatePoint(opt.kind, opt.ptType)}
                >
                  {opt.label}
                </button>
              ))}
              <button
                className="ctx-btn ctx-btn--success"
                onClick={handleRenameSketchPoint}
              >
                Rename
              </button>
              <button
                className="ctx-btn ctx-btn--danger"
                onClick={handleDeleteSketchPoint}
                disabled={Boolean(pointStays)}
              >
                ✕ Delete point
              </button>
              {pointStays && <div className="ctx-label">{pointStays}</div>}
              <button
                className="ctx-btn ctx-btn--ghost"
                onClick={() => setContextMenu(null)}
              >
                Cancel
              </button>
            </>
          )}
        </div>
      )}

      <ExportModal
        isOpen={isExportModalOpen}
        onClose={() => {
          setIsExportModalOpen(false);
          setIsExporting(false);
          setExportProgress(0);
        }}
        onExport={handleFinalExport}
        mapData={{
          mgrs: mapData.mgrs,
          elevation: gridElevation,
          latLong: latLong,
        }}
        flightData={judgedFlightData}
        proximityAlerts={proximityAlerts}
        activeNotams={activeNotams}
        cardMap={cardMap}
      />

      <ForeFlightModal
        route={foreFlightShare?.route ?? null}
        set={foreFlightShare?.set ?? null}
        onClose={() => setForeFlightShare(null)}
      />

      {editingThreat && (
        <ThreatDialog
          editing={editingThreat}
          onSave={(threat) => saveThreat(threat, { createSet: inPack ? (first) => packs.packThreats.createItem("", [first]) : undefined })}
          onCancel={cancelThreatEdit}
        />
      )}

      {showThreatExport && (
        <ThreatExportModal
          sets={threatSets.sets}
          initialSetId={showThreatExport.setId ?? null}
          onDownload={({ setId, format }) => exportKmzFile(threatFileName(setId), { setId, format })}
          onDownloadThs={({ setId }) => exportThsFile(threatFileName(setId), { setId })}
          onClose={() => setShowThreatExport(null)}
        />
      )}

      {showOverlay && map && (
        <MissionOverlayDialog
          map={map}
          defaultName={inPack ? packs.meta?.name || "MISSION OVERLAY" : activeDiagram?.name || "MISSION OVERLAY"}
          mapStyle={mapStyle}
          notify={toast}
          onClose={() => setShowOverlay(false)}
        />
      )}

      {showStrips && (
        <StripChartsDialog
          routes={stripRoutes}
          stops={lzCards.filter((d) => d?.target).map((d) => ({ name: d.name, target: d.target }))}
          threats={feat.threats ? threats.filter((t) => t.visible !== false) : []}
          layers={mapLayers.drawn}
          showDoghouses={showRouteDoghouses}
          showTicks={showRouteTicks}
          tickInterval={routeTickInterval}
          defaultName={inPack ? packs.meta?.name || "ROUTES" : "ROUTES"}
          notify={toast}
          onClose={() => setShowStrips(false)}
        />
      )}

      {showMissionPdf && (
        <MissionPdfDialog
          routes={stripRoutes}
          flots={shownFlots}
          phaseLines={shownPhaseLines}
          threats={pdfThreats}
          lzs={pdfLzs}
          pointSets={shownPointSets}
          winds={winds}
          defaultName={inPack ? packs.meta?.name || "MISSION" : "MISSION"}
          notify={toast}
          onClose={() => setShowMissionPdf(false)}
        />
      )}

      {showUnitBuilder && (
        <UnitBuilder onSubmit={addUnit} onClose={() => setShowUnitBuilder(false)} />
      )}

      {is3DOpen && activeDiagram?.target && (
        <Lz3DWindow
          label={
            `${activeDiagram.flightData?.lz_label || "LZ"} ` +
            `${activeDiagram.flightData?.lz_name || activeDiagram.name || ""}`.trim()
          }
          lat={activeDiagram.target.lat}
          lon={activeDiagram.target.lon}
          saved={activeDiagram.savedId != null}
          importedRoutes={shownImported}
          sketchedRoutes={shownSketches}
          onClose={() => setIs3DOpen(false)}
        />
      )}

      {isAircraftModalOpen && (
        <AircraftProfileModal
          masterProfiles={masterProfiles}
          customProfiles={customProfiles}
          onCreate={createProfile}
          onUpdate={updateProfile}
          onDelete={deleteProfile}
          onClose={() => setIsAircraftModalOpen(false)}
        />
      )}

      {editingUnit && (
        <UnitBuilder
          initial={editingUnit}
          onSubmit={(data) => updateUnit(editingUnit.id, data)}
          onDelete={() => deleteUnit(editingUnit.id)}
          onClose={() => setEditingUnit(null)}
        />
      )}

      {packs.dialogs}
      {lzSaves.dialogs}
      {routeSaves.dialogs}
      {imports.dialog}
      {nameAsk && <NameDialog {...nameAsk} onCancel={() => setNameAsk(null)} />}
      {pointAsk && <PointDialog ask={pointAsk} sets={shownPointSets} near={targetNear} onCancel={() => setPointAsk(null)} onSave={savePointFromDialog} />}
      {pointRemoval && (
        <ConfirmDialog
          title={`Delete ${pointRemoval.point.name || "this point"}?`}
          confirmLabel="Delete point"
          confirmTone="danger"
          onCancel={() => setPointRemoval(null)}
          onConfirm={() => {
            localPoints.removePoint(pointRemoval.set.id, pointRemoval.point.id);
            setPointRemoval(null);
          }}
        >
          It is taken out of {pointRemoval.set.name}.{pointRemoval.set.savedId ? " The Library copy changes when you next update it." : ""}
        </ConfirmDialog>
      )}
      {closingSet && closingState && (
        <ConfirmDialog
          title={`Save changes to ${closingState.name}?`}
          text={`You have unsaved changes. If you close ${closingSet.measures ? "these control measures" : "these routes"} now they are lost.`}
          icon="alertTriangle"
          iconTone="warn"
          confirmLabel="Save"
          confirmIcon="save"
          secondary={{
            label: "Don’t save",
            tone: "danger-soft",
            onClick: () => {
              dropRouteSet(closingSet);
              setClosingSet(null);
            },
          }}
          onCancel={() => setClosingSet(null)}
          onConfirm={() => {
            const set = closingSet;
            setClosingSet(null);
            routeSaves.save(set.key, { then: () => dropRouteSet(set) });
          }}
        />
      )}
      {libraryTab && (
        <LibraryDialog
          initialTab={libraryTab}
          sources={libraryView}
          onClose={() => setLibraryTab(null)}
          onAddToPack={feat.mission_packs && !inPack ? (tab, entry) => packs.addToPack(PACK_KIND[tab], entry) : undefined}
          openLabel={inPack ? "Add to pack" : "Open"}
          openingLabel={inPack ? "Adding" : "Opening"}
          subtitle={inPack ? `Everything you have saved. Adding one puts a copy of it in ${packs.meta?.name ?? "the pack"}.` : undefined}
          // Already in a pack, the switcher is a click away in the top bar and the sentence would not fit.
          onOpenPacks={feat.mission_packs && !inPack ? openWorkspaceSwitcher : undefined}
        />
      )}
      {surveysOpen && (user?.is_admin || feat.lz_surveys) && (
        <SurveyBook isAdmin={Boolean(user?.is_admin)} onClose={() => setSurveysOpen(false)} />
      )}
      {briefOpen && feat.mission_brief && (
        <BriefSetup
          brief={brief}
          title={inPack ? packs.meta?.name ?? "the pack" : "this session"}
          threatCount={feat.threats ? threats.length : 0}
          onClose={() => setBriefOpen(false)}
          onPresent={presentBrief}
        />
      )}
      {pickers.msnx.element}
      {pickers.lps.element}
      {pickers.ths.element}
      {pickers.routefile.element}
      {pickers.overlay.element}
      {pickers.document.element}
      {pickers.documentToLibrary.element}
      {documents.dialogs}
      {pickers.any.element}

      {exportSuccess && (
        <div className="success-toast">
          <span>✅ LZ/PZ Card successfully exported.</span>
        </div>
      )}

      {loading && (
        <div className="loading-overlay">
          <div className="loader-container">
            <div className="spinner"></div>
            <div className="loading-text">
              Performing terrain and LZ/PZ analysis...
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

export default App;
