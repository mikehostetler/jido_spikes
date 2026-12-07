defmodule JidoFactory.BootTest do
  use ExUnit.Case, async: false

  alias Jido.Factory
  alias JidoFactory.{Boot, Factories, Hozen, Saves}

  test "Boot starts a factory again when it is not alive" do
    File.rm_rf!(Saves.dir())
    boot = start_supervised!({Boot, modules: [Hozen], name: :boot_test})
    :sys.get_state(boot)
    first = Hozen.factory()
    assert Factories.alive?(first)

    Factory.stop(first)
    refute Factories.alive?(first)
    send(boot, :check)
    :sys.get_state(boot)

    second = Hozen.factory()
    on_exit(fn -> Factories.stop(second) end)
    assert second != first and Factories.alive?(second)
    assert Factories.successor(first) == second
  end
end
