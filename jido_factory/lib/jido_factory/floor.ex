defmodule JidoFactory.Floor do
  @moduledoc "The simulation profile of the demo Blueprint: the mock work time of each step. Positions are in the Blueprint."

  @timing %{
    workshop: 5.0,
    approve: 3.0,
    collect: 2.5,
    triage: 3.0,
    prepare: 3.0,
    design: 3.5,
    implement: 6.0,
    check: 3.0,
    audit: 3.0,
    review: 4.0,
    deliver: 3.0,
    verify: 3.0,
    accept: 3.0
  }

  def timing, do: @timing
end
