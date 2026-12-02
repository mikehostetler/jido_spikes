defmodule JidoFactory.MixProject do
  use Mix.Project

  def project do
    [
      app: :jido_factory,
      version: "0.1.0",
      elixir: "~> 1.19",
      elixirc_paths: ["lib"],
      start_permanent: false,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  def application do
    [mod: {JidoFactory.Application, []}, extra_applications: [:logger, :runtime_tools]]
  end

  defp deps do
    [
      # Local Jido packages.
      {:jido, path: "../../jido_core/jido", override: true},
      # Jidoka is a full application that needs PostgreSQL at start, so this
      # spike loads its code and does not start it. Jidoka's router expands a
      # jido_studio macro, and Jidoka declares jido_studio only for dev and
      # test. `env: :dev` makes that dependency available to this app.
      {:jidoka, path: "../../jidoka", env: :dev, runtime: false},
      {:ash, "~> 3.34"},
      {:phoenix, "~> 1.8"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_view, "~> 1.2"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:jason, "~> 1.2"},
      {:bandit, "~> 1.5"}
    ]
  end

  defp aliases do
    [setup: ["deps.get", "assets.copy"], "assets.copy": &copy_assets/1]
  end

  # No asset pipeline: the browser loads the prebuilt Phoenix client files.
  defp copy_assets(_) do
    File.mkdir_p!("priv/static/assets")

    for {dep, file} <- [phoenix: "phoenix.min.js", phoenix_live_view: "phoenix_live_view.min.js"] do
      File.cp!(
        Path.join(["deps", to_string(dep), "priv/static", file]),
        Path.join("priv/static/assets", file)
      )
    end
  end
end
