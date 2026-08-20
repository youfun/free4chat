import { render, screen } from "@testing-library/react"

import Home from "../src/pages/index"

it("renders the service notice", () => {
  render(<Home />)

  expect(
    screen.getByText(/This website will collect some runtime techinical data/)
  ).toBeInTheDocument()
})
