defmodule Free4chatWeb.ErrorHTML do
  use Free4chatWeb, :html

  def render(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end
end
