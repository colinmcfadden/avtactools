import React from "react";
import { render, screen } from "@testing-library/react";
import ExportModal from "./ExportModal";
import { CARD_MAP_WORDS } from "./printBase";

const open = (props) =>
  render(
    <ExportModal isOpen onClose={() => {}} onExport={() => {}} mapData={{}} flightData={{}} proximityAlerts={[]} activeNotams={{}} {...props} />,
  );

describe("the LZ card's export dialog", () => {
  it("says which map the card was drawn on in place of Mapbox's, and why", () => {
    open({ cardMap: CARD_MAP_WORDS.naip });
    expect(
      screen.getByText(`Map on the card: ${CARD_MAP_WORDS.naip}. Mapbox’s maps are not printed: its terms allow no printed copy.`),
    ).toBeInTheDocument();
  });

  it("says nothing of the map when the card is on the screen's own", () => {
    open({ cardMap: null });
    expect(screen.queryByText(/Map on the card/)).toBeNull();
  });
});
