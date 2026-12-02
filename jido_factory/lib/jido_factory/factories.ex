defmodule JidoFactory.Factories do
  @moduledoc "The running factories of this app, with the view data of each one."

  alias Jido.{Blueprint, Factory}

  def put(id, info), do: :persistent_term.put({__MODULE__, id}, info)
  def get(id), do: :persistent_term.get({__MODULE__, id}, nil)

  @doc "The running factories: `{id, info}`."
  def list do
    Jido.Factory.Registry
    |> Registry.select([{{:"$1", :_, :_}, [], [:"$1"]}])
    |> Enum.map(&{&1, get(&1)})
    |> Enum.reject(fn {_id, info} -> is_nil(info) end)
    |> Enum.sort()
  end

  @doc "Starts a designed factory from a Blueprint value and returns its ID."
  def start(%Blueprint{} = blueprint, title) do
    id = "#{blueprint.name}-#{System.unique_integer([:positive])}"

    with {:ok, definition} <- Factory.define(blueprint),
         {:ok, ^id} <-
           Factory.start(JidoFactory.Jido, definition,
             id: id,
             runtime: [
               pubsub: JidoFactory.PubSub,
               topic: "factory:" <> id,
               profile: %{default_work: 1.6}
             ]
           ) do
      put(id, %{title: title, demo: false})
      {:ok, id}
    end
  end

  def stop(id) do
    Factory.stop(id)
    :persistent_term.erase({__MODULE__, id})
    :ok
  end
end
