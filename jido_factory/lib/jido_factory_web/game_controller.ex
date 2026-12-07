defmodule JidoFactoryWeb.GameController do
  @moduledoc "Serves the game page. The page is static: Phaser draws the floor in an isometric or top-down view, and a channel carries all data."
  use Phoenix.Controller, formats: [:html]

  alias JidoFactory.{Demo, Factories}

  def show(conn, params) do
    id = params["id"] || Demo.factory()

    cond do
      Factories.alive?(id) ->
        html(conn, page(id, Factories.get(id).title))

      # The factory of this ID is gone. Go to the factory that took its place.
      new = Factories.successor(id) ->
        redirect(conn, to: "/game/" <> new)

      true ->
        conn |> put_status(404) |> html("<p>No such factory.</p>")
    end
  end

  defp page(id, title) do
    links =
      for {other, info} <- Factories.list(), into: "" do
        ~s(<a href="/game/#{other}"#{if other == id, do: ~s( class="on"), else: ""}>#{Plug.HTML.html_escape(info.title)}</a>)
      end

    """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>#{Plug.HTML.html_escape(title)} · floor game</title>
        <link rel="stylesheet" href="/assets/game.css" />
        <script defer src="/assets/phoenix.min.js"></script>
        <script defer src="/assets/vendor/phaser.min.js"></script>
        <script defer src="/assets/game.js"></script>
      </head>
      <body data-factory="#{id}">
        <div id="game"></div>
        <div id="hud-top">
          <b>#{Plug.HTML.html_escape(title)}</b>
          <span class="links">#{links}<a href="/f/#{id}">Floor page</a><a href="/design">Design</a></span>
          <button id="view" type="button">View: isometric</button>
          <button id="build" type="button" hidden>Build: off</button>
          <span id="stats"></span>
        </div>
        <div id="roster"><h3>On the floor</h3><ul id="players"></ul></div>
        <div id="log"><h3>Events</h3><ol id="events"></ol></div>
        <div id="palette"><h3>Palette</h3><div id="sprites"></div></div>
        <div id="draft" hidden></div>
        <div id="inspect" hidden></div>
        <div id="prompt" hidden></div>
        <div id="help">Click a part to inspect it and walk there · Move: W A S D or the arrow keys · Decide at a gate: 1 2 3 · Release a stop: F · Gates mode: M · View: V · Build mode: B · Zoom: Q, E, or the wheel</div>
      </body>
    </html>
    """
  end
end
