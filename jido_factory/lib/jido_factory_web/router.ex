defmodule JidoFactoryWeb.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {JidoFactoryWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  scope "/", JidoFactoryWeb do
    pipe_through :browser
    live "/", FloorLive
    live "/f/:id", FloorLive
    live "/design", DesignLive
  end

  pipeline :plain do
    plug :accepts, ["html"]
    plug :put_secure_browser_headers
  end

  # The floor game. It is a static page with a channel, not a LiveView.
  scope "/", JidoFactoryWeb do
    pipe_through :plain
    get "/game", GameController, :show
    get "/game/:id", GameController, :show
  end
end
