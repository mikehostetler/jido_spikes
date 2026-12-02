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
      [
        Supervisor.child_spec(
          {Task,
           fn ->
             {:ok, _id} = JidoFactory.Demo.start()
             {:ok, _id} = JidoFactory.BeamWeaver.start()
           end},
          id: :demo_factory
        ),
        JidoFactoryWeb.Endpoint
      ]
    else
      []
    end
  end
end
