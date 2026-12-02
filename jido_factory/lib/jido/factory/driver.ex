defmodule Jido.Factory.Driver do
  @moduledoc """
  The default driver. People submit the work, and a gate decision in
  automatic mode is the first outcome of the gate.
  """

  def sources(_summary, memo), do: {[], memo}

  def decorate(item, n) do
    id = "#{item.type |> to_string() |> String.upcase()}-#{n}"
    %{item | id: id, label: item[:label] || id}
  end

  def decide(step, _item), do: %{decision: step |> Map.get(:outcomes, ["approve"]) |> hd()}
end
