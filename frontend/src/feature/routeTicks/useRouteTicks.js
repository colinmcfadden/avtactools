import { useCallback, useState } from "react";
import { DEFAULT_TICK_INTERVAL, TICK_INTERVALS } from "./routeTicks";

/**
 * Whether the map draws tick marks along the routes shown (routeTicks.js), and how far apart in time. On until someone turns
 * them off, at 30 s until another interval is chosen; both remembered in this browser, as the route doghouses' switch is: how
 * this person likes the map, not part of a plan, so neither saved nor synced. Storage that cannot be read or written leaves
 * them as they start, and the choice simply not remembered.
 */
export const ROUTE_TICKS_STORAGE_KEY = "ezpz.routeTicks";
export const ROUTE_TICK_INTERVAL_STORAGE_KEY = "ezpz.routeTickInterval";

const read = (key) => {
  try {
    return window.localStorage.getItem(key);
  } catch {
    return null;
  }
};

const write = (key, value) => {
  try {
    if (value === null) window.localStorage.removeItem(key);
    else window.localStorage.setItem(key, value);
  } catch {
    // Not remembered across reloads; nothing else depends on it.
  }
};

const readInterval = () => {
  const stored = Number(read(ROUTE_TICK_INTERVAL_STORAGE_KEY));
  return TICK_INTERVALS.includes(stored) ? stored : DEFAULT_TICK_INTERVAL;
};

const useRouteTicks = () => {
  const [showRouteTicks, setShown] = useState(() => read(ROUTE_TICKS_STORAGE_KEY) !== "off");
  const [routeTickInterval, setIntervalState] = useState(readInterval);
  const setShowRouteTicks = useCallback((on) => {
    setShown(Boolean(on));
    write(ROUTE_TICKS_STORAGE_KEY, on ? null : "off");
  }, []);
  // Only an interval offered is taken; anything else changes nothing.
  const setRouteTickInterval = useCallback((seconds) => {
    if (!TICK_INTERVALS.includes(seconds)) return;
    setIntervalState(seconds);
    write(ROUTE_TICK_INTERVAL_STORAGE_KEY, seconds === DEFAULT_TICK_INTERVAL ? null : String(seconds));
  }, []);
  return { showRouteTicks, setShowRouteTicks, routeTickInterval, setRouteTickInterval };
};

export default useRouteTicks;
