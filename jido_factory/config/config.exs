import Config

# Jidoka is a compile-time dependency in this spike. Its modules read
# compile-time settings, so this file loads the Jidoka configuration first.
import_config "../../../jidoka/config/config.exs"

config :jido_factory, JidoFactory.Jido, persistence: {Jido.Persistence.ETS, table: :jido_factory}

config :jido_factory, ash_domains: [JidoFactory.Stores]

config :jido_factory, JidoFactoryWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "localhost"],
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT") || "4040")],
  server: config_env() != :test,
  check_origin: false,
  code_reloader: false,
  secret_key_base: String.duplicate("jido_factory_spike_only_", 3),
  live_view: [signing_salt: "jido_factory"],
  pubsub_server: JidoFactory.PubSub,
  render_errors: [formats: [html: JidoFactoryWeb.ErrorHTML], layout: false]

config :phoenix, :json_library, Jason
config :logger, level: :info

# Tests start a Factory for each case and do not start the web endpoint.
if config_env() == :test do
  config :jido_factory, start_demo: false
  config :logger, level: :warning
end
