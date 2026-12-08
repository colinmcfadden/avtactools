import { STRIP_LAYOUTS } from "../feature/stripExport/stripExport";
import { UPDATE, writeFixture } from "./fixtureIO";
import { readFixture } from "./readFixture";

// contracts/fixtures/brief/strip-layouts.json: how many of the Export menu's strip charts go on a page and the size each is cut
// and printed to (cm), by paper (feature/stripExport's STRIP_LAYOUTS). The web cuts the strips to it and the server lays the
// pages out by it (backend/brief/pages.py's STRIP_LAYOUTS, held to this file by tests/test_strip_export.py), so a strip is
// always the size of the box it is printed in. Regenerate with
//   cd frontend && UPDATE_CONTRACTS=1 npx vitest run src/contracts/stripLayout
// and change the server's table to match.

const FIXTURE = "brief/strip-layouts.json";

const document_ = () => ({
  generatedBy: "frontend/src/contracts/stripLayoutFixtures.test.js (UPDATE_CONTRACTS=1)",
  layouts: STRIP_LAYOUTS,
});

describe("brief/strip-layouts.json", () => {
  if (UPDATE) {
    it("writes the fixture", () => {
      writeFixture(FIXTURE, `${JSON.stringify(document_(), null, 2)}\n`);
    });
    return;
  }

  it("is the web's table of layouts", () => {
    expect(readFixture(FIXTURE)).toEqual(JSON.parse(JSON.stringify(document_())));
  });
});
