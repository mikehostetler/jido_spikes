defmodule JidoFactoryWeb.FloorLiveTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Jido.Factory
  alias JidoFactory.Demo

  @endpoint JidoFactoryWeb.Endpoint

  setup do
    {:ok, id} = Demo.start(clock: :manual)
    on_exit(fn -> Factory.stop(id) end)
    start_supervised!(JidoFactoryWeb.Endpoint)
    {:ok, conn: build_conn()}
  end

  test "the floor shows the Blueprint, an edit changes it, and a person can close a gate", %{
    conn: conn
  } do
    :ok = Factory.gates(Demo.factory(), :manual)
    :ok = Factory.advance(Demo.factory(), 14)
    {:ok, view, html} = live(conn, "/")
    assert html =~ "Jido Factory"

    # The Blueprint DSL tab shows the generated source.
    assert view |> element("button", "Blueprint DSL") |> render_click() =~
             "station :implement, action: JidoFactory.Stations.Implement"

    assert view |> element("button", "Lowered Flows") |> render_click() =~
             ~s(await &quot;review&quot;, event: &quot;work.review&quot;)

    # An edit on the selected station changes the Blueprint value.
    view |> element("button", "Inspect") |> render_click()
    assert render_hook(view, "select", %{"type" => "node", "id" => "implement"}) =~ "Jido.Action"
    render_click(view, "edit", %{"key" => "slots", "id" => "implement", "d" => "1"})
    assert Jido.Blueprint.step(Factory.blueprint(Demo.factory()), :implement).slots == 3
    assert view |> element("button", "Blueprint DSL") |> render_click() =~ "slots: 3"

    # In manual mode the plan waits at its gate as a Durable wait until a person decides.
    plan =
      Enum.find(
        Factory.snapshot(Demo.factory()).items,
        &(&1.type == :plan and &1.phase == :waiting)
      )

    assert plan, "a plan waits at the Approve plan gate"
    view |> element("button", "Inspect") |> render_click()

    assert render_hook(view, "select", %{"type" => "item", "id" => plan.id}) =~
             "Durable wait, open"

    render_click(view, "decide", %{"id" => plan.id, "decision" => "approve"})
    orders = Enum.filter(Factory.snapshot(Demo.factory()).items, &(&1.type == :order))
    assert length(orders) == 3
  end
end
