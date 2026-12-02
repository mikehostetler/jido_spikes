defmodule JidoFactory.BeamWeaver.Floor do
  @moduledoc "The simulation profile of the BeamWeaver Blueprint: the work time of each step. Positions are in the Blueprint."

  @timing %{open_checkout: 2.0, plan: 2.5, implement: 3.0, check: 2.5, review: 4.0, deliver: 2.5}

  def timing, do: @timing
end
