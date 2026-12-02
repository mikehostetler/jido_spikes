defmodule JidoFactory.Agents.Foreman do
  @moduledoc """
  Holds the work-in-progress limit of one flow.

  The Factory asks for admission before an item leaves the first queue of a
  flow, and releases the place when the item reaches a sink.
  """

  use Jido.Agent, name: "jido_factory_foreman"

  alias Jido.Joi

  state do
    schema(
      Joi.object(%{
        limit: Joi.integer() |> Joi.default(4),
        active: Joi.array(Joi.string()) |> Joi.default([])
      })
    )
  end

  routes do
    signal_source("/jido_factory/foreman")

    route "factory.admit", as: :admit do
      action %{id: id}, schema: Joi.object(%{id: Joi.string()}), context: context do
        %{limit: limit, active: active} = state = context.agent_state

        cond do
          id in active -> {:ok, state}
          length(active) < limit -> {:ok, %{state | active: active ++ [id]}}
          true -> {:error, :limit_reached}
        end
      end
    end

    route "factory.release", as: :release do
      action %{id: id}, schema: Joi.object(%{id: Joi.string()}), context: context do
        state = context.agent_state
        {:ok, %{state | active: List.delete(state.active, id)}}
      end
    end

    route "factory.limit", as: :limit do
      action %{limit: limit}, schema: Joi.object(%{limit: Joi.integer()}), context: context do
        {:ok, %{context.agent_state | limit: limit}}
      end
    end
  end
end
