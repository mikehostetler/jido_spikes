defmodule JidoFactory.Agents.Monitor do
  @moduledoc """
  Receives each observation from an outside system and counts it by source.

  The Factory sends one Signal for each item that a source emits into a flow
  that this Agent starts.
  """

  use Jido.Agent, name: "jido_factory_monitor"

  alias Jido.Joi

  state do
    schema(Joi.object(%{observed: Joi.map() |> Joi.default(%{})}))
  end

  routes do
    signal_source("/jido_factory/monitor")

    route "factory.observe", as: :observe do
      action %{source: source}, schema: Joi.object(%{source: Joi.string()}), context: context do
        {:ok, %{observed: Map.update(context.agent_state.observed, source, 1, &(&1 + 1))}}
      end
    end
  end
end
