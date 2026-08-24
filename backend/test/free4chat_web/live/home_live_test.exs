defmodule Free4chatWeb.HomeLiveTest do
  use Free4chatWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "renders the join form", %{conn: conn} do
    {:ok, view, html} = live(conn, "/")

    assert html =~ "Real-time voice rooms"
    assert has_element?(view, "form")
    assert has_element?(view, "input[name=room_id]")
    assert has_element?(view, "input[name=nickname]")
  end

  test "navigates into a room", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    {:ok, room_view, html} =
      view
      |> form("form", %{room_id: "demo", nickname: "alice"})
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "Room#demo" or has_element?(room_view, "h1")
  end
end
