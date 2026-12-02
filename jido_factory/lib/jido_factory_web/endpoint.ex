defmodule JidoFactoryWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :jido_factory

  @session_options [
    store: :cookie,
    key: "_jido_factory_key",
    signing_salt: "jido_factory",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: false

  socket "/socket", JidoFactoryWeb.UserSocket, websocket: true, longpoll: false

  plug Plug.Static, at: "/", from: :jido_factory, gzip: false, only: ~w(assets)
  plug Plug.RequestId
  plug Plug.Parsers, parsers: [:urlencoded, :multipart, :json], pass: ["*/*"], json_decoder: Jason
  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug JidoFactoryWeb.Router
end
