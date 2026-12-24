import { fireEvent, render, screen } from "@testing-library/react";
import React from "react";
import TopBar from "./TopBar";

const open = (canImport, onImport = vi.fn()) => {
  render(<TopBar canImport={canImport} onImport={onImport} user={{ name: "Map Tester" }} />);
  fireEvent.click(screen.getByRole("button", { name: /Import/ }));
  return onImport;
};

describe("the Import menu's map layers", () => {
  it("are offered where the account may keep one, and choosing it opens the map layer picker", () => {
    const onImport = open({ maplayer: true });
    fireEvent.click(screen.getByRole("menuitem", { name: /Map layer/ }));
    expect(onImport).toHaveBeenCalledWith("maplayer");
  });

  it("are shown but off where there is nowhere to keep one (no cloud save, a read-only pack)", () => {
    open({ maplayer: false });
    expect(screen.getByRole("menuitem", { name: /Map layer/ })).toBeDisabled();
  });

  it("are not offered at all to an account without them", () => {
    open({});
    expect(screen.queryByRole("menuitem", { name: /Map layer/ })).toBeNull();
  });
});
