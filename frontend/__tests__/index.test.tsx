import { render, screen } from "@testing-library/react"

import Home from "../src/pages/index"

describe("Home", () => {
  it("renders the room join form", () => {
    render(<Home />)

    expect(screen.getByLabelText("Room")).toBeInTheDocument()
    expect(screen.getByLabelText("Nickname")).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Go" })).toBeInTheDocument()
  })
})
