defmodule JidoFactory.Boot do
  @moduledoc """
  Starts the factories of the app, and starts one again when it is not alive.

  A factory is a Jido Agent below the Jido supervisor. If that supervisor
  starts again, its factories are gone. This process then starts new ones.
  A new factory has a new ID. The Hozen floor continues from its save.
  """
  use GenServer
  require Logger

  @check_ms 3_000
  @modules [JidoFactory.Demo, JidoFactory.BeamWeaver, JidoFactory.Hozen]

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: opts[:name] || __MODULE__)

  @impl true
  def init(opts) do
    send(self(), :check)
    {:ok, %{modules: opts[:modules] || @modules}}
  end

  @impl true
  def handle_info(:check, state) do
    for module <- state.modules, do: ensure(module)
    Process.send_after(self(), :check, @check_ms)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp ensure(module) do
    id = module.factory()

    unless id && JidoFactory.Factories.alive?(id) do
      if id do
        Logger.error("Factory #{id} is not alive. Boot starts #{inspect(module)} again.")
        clean(id)
      end

      case module.start() do
        {:ok, new} -> if id, do: Logger.error("Factory #{new} takes the place of #{id}.")
        other -> Logger.error("#{inspect(module)} did not start: #{inspect(other)}")
      end
    end
  catch
    kind, reason ->
      Logger.error("#{inspect(module)} did not start: #{inspect({kind, reason})}")
  end

  # Stops the game processes of a factory that is gone. Its view data stays,
  # so a page with the old ID can go to the factory that took its place.
  defp clean(id) do
    for {pid, _} <-
          Registry.select(JidoFactory.Game.Registry, [
            {{:"$1", :"$2", :_}, [{:==, {:element, 1, :"$1"}, id}], [{{:"$2", :"$1"}}]}
          ]) do
      DynamicSupervisor.terminate_child(JidoFactory.Game.Supervisor, pid)
    end

    Jido.Factory.stop(id)
  catch
    _kind, _reason -> :ok
  end
end
