defmodule JidoFactory.Game.Fixer do
  @moduledoc """
  The Jido Agent behind the Fixer player. It answers a reported WorkStop.

  The answer is a fixed rule, not a model: it releases each stop, and it
  counts the stops of each scope. A real system replaces the route handler
  with an Agent that corrects the condition before it releases the stop.
  """
  use Jido.Agent, name: "floor_fixer"

  alias Jido.Joi

  state do
    schema(
      Joi.object(%{
        released: Joi.integer() |> Joi.default(0),
        decision: Joi.string() |> Joi.default(""),
        last_reason: Joi.string() |> Joi.default("")
      })
    )
  end

  routes do
    signal_source("/jido_factory/floor")

    route "floor.stop.reported", as: :stop do
      action %{reason: reason},
        schema:
          Joi.object(%{
            item: Joi.string(),
            station: Joi.string(),
            scope: Joi.string(),
            reason: Joi.string()
          }),
        context: context do
        {:ok,
         %{released: context.agent_state.released + 1, decision: "release", last_reason: reason}}
      end

      reply("floor.stop.answered", from: output())
    end
  end
end
