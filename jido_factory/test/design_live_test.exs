defmodule JidoFactoryWeb.DesignLiveTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Jido.Factory
  alias JidoFactory.{Factories, Stores}

  @endpoint JidoFactoryWeb.Endpoint

  setup do
    start_supervised!(JidoFactoryWeb.Endpoint)
    {:ok, conn: build_conn()}
  end

  test "a person designs a factory from the catalog, starts it, and submits work", %{conn: conn} do
    {:ok, view, html} = live(conn, "/design")
    assert html =~ "Design a factory"
    assert html =~ "Normalize"

    render_change(view, "rename", %{"name" => "Note works"})
    render_click(view, "add", %{"kind" => "station", "catalog" => "work/normalize"})
    render_click(view, "add", %{"kind" => "station", "catalog" => "work/word-count"})
    render_click(view, "add", %{"kind" => "gate"})
    html = render_click(view, "add", %{"kind" => "station", "catalog" => "work/checksum"})
    assert html =~ "Selected: Checksum"

    # The generated Blueprint and its lowered Flow follow the draft.
    dsl = view |> element("button", "Blueprint DSL") |> render_click()
    assert dsl =~ ~s(use Jido.Blueprint, name: &quot;note_works&quot;)
    assert dsl =~ "action: JidoFactory.Work.WordCount"

    assert view |> element("button", "Lowered Flows") |> render_click() =~
             ~s(await &quot;review_3&quot;, event: &quot;doc.review&quot;)

    # Start the factory. The page goes to the floor of the new Factory Agent.
    {:error, {:live_redirect, %{to: "/f/" <> id}}} = render_click(view, "start", %{})
    on_exit(fn -> Factories.stop(id) end)
    assert is_pid(Jido.whereis_agent(JidoFactory.Jido, id))
    assert {:ok, %{limit: 2}} = Factory.agent_state(id, :lead)

    {:ok, floor, html} = live(conn, "/f/" <> id)
    assert html =~ "Note works"
    assert html =~ "Submit work"

    render_submit(floor, "submit", %{
      "title" => "",
      "text" => "Hello   factory.  This is real work."
    })

    :ok = Factory.speed(id, 4)

    doc =
      wait(fn ->
        case Stores.fetch(Stores.Document, "DOC-1") do
          %{state: "Complete"} = doc -> doc
          _ -> nil
        end
      end)

    assert doc.title == "Hello   factory.  This is real work."
    assert %{text: "Hello factory. This is real work.", words: 6, reviews: ["approve"]} = doc.data
    assert render(floor) =~ doc.data.sha256
  end

  defp wait(fun, tries \\ 100) do
    case fun.() do
      %{} = result -> result
      _ when tries > 0 -> Process.sleep(100) && wait(fun, tries - 1)
      other -> flunk("no result: #{inspect(other)}")
    end
  end
end
