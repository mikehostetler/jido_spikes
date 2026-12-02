defmodule JidoFactory.Factory do
  @moduledoc """
  The demo Factory: a Jido Agent that runs the software factory Blueprint.

  The Blueprint's Foreman and Monitor are topology members of this Agent.
  """
  use Jido.Factory,
    name: "software_factory",
    blueprint: JidoFactory.Blueprints.SoftwareFactory,
    driver: JidoFactory.Demo,
    floor: JidoFactory.Floor
end
