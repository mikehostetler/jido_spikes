defmodule Jido.Factory.Agent do
  @moduledoc """
  The base Factory Agent, with no Blueprint.

  `Jido.Factory.define/2` adds a Blueprint value to this definition. Use it
  for a Factory that a person designs at run time.
  """
  use Jido.Factory, name: "jido_factory_agent"
end
