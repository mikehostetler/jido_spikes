defmodule JidoFactory.Game.Reviewer do
  @moduledoc """
  The Jido Agent behind the agent player. It decides at a gate.

  The decision is a fixed rule, not a model: it selects the first outcome of
  the gate, and it rejects a candidate that carries a reject flag. A real
  system replaces the route handler with a reasoning Agent.
  """
  use Jido.Agent, name: "floor_reviewer"

  alias Jido.Joi

  state do
    schema(
      Joi.object(%{
        reviewed: Joi.integer() |> Joi.default(0),
        decision: Joi.string() |> Joi.default("")
      })
    )
  end

  routes do
    signal_source("/jido_factory/floor")

    route "floor.review.requested", as: :review do
      action %{outcomes: outcomes, reject: reject},
        schema:
          Joi.object(%{
            item: Joi.string(),
            gate: Joi.string(),
            outcomes: Joi.array(Joi.string()),
            reject: Joi.boolean()
          }),
        context: context do
        decision = if reject and "reject" in outcomes, do: "reject", else: hd(outcomes)
        {:ok, %{reviewed: context.agent_state.reviewed + 1, decision: decision}}
      end

      reply("floor.review.decided", from: output())
    end
  end
end
