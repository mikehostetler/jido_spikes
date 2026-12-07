defmodule JidoFactory.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        {Phoenix.PubSub, name: JidoFactory.PubSub},
        # Jido.Factory.Runtime registers here under the ID of its Factory Agent.
        {Registry, keys: :unique, name: Jido.Factory.Registry},
        JidoFactory.Jido,
        # The floor game: players, and the Jido agents that walk the floor.
        JidoFactoryWeb.Presence,
        {Registry, keys: :unique, name: JidoFactory.Game.Registry},
        {DynamicSupervisor, name: JidoFactory.Game.Supervisor, strategy: :one_for_one}
      ] ++ runtime_children()

    Supervisor.start_link(children, strategy: :one_for_one, name: JidoFactory.Supervisor)
  end

  # Tests start their own Factory. The app starts the demo Factory and the web endpoint.
  defp runtime_children do
    if Application.get_env(:jido_factory, :start_demo, true) do
      # Errors also go to a file, so the first error of a failure is not lost.
      File.mkdir_p!("log")

      :logger.add_handler(:error_file, :logger_std_h, %{
        level: :error,
        config: %{file: ~c"log/error.log", max_no_bytes: 2_000_000, max_no_files: 3},
        formatter: Logger.Formatter.new(format: "$date $time [$level] $message\n")
      })

      [
        JidoFactory.Boot,
        JidoFactoryWeb.Endpoint
      ]
    else
      []
    end
  end
end
