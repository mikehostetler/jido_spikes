defmodule JidoFactory.BeamWeaverTest do
  use ExUnit.Case, async: false

  alias Jido.{Blueprint, Factory}
  alias Jido.Blueprint.Lower
  alias JidoFactory.{BeamWeaver, Stores}
  alias JidoFactory.BeamWeaver.Git

  @endpoint JidoFactoryWeb.Endpoint

  setup do
    {:ok, id} = BeamWeaver.start(clock: :manual)
    on_exit(fn -> Factory.stop(id) end)
    {:ok, factory: id, repository: BeamWeaver.repository()}
  end

  test "the page shows a BeamWeaver order with its patch at the review gate", %{
    factory: factory,
    repository: repository
  } do
    import Phoenix.ConnTest
    import Phoenix.LiveViewTest
    start_supervised!(JidoFactoryWeb.Endpoint)
    :ok = Factory.gates(factory, :manual)
    submit(factory, repository, "Add a guide", "docs/guide.md", "# Guide\n")
    :ok = Factory.advance(factory, 25)

    {:ok, view, html} = live(build_conn(), "/f/" <> factory)
    assert html =~ "BeamWeaver work orders"
    assert html =~ "File path in the repository"
    panel = render_hook(view, "select", %{"type" => "item", "id" => "BW-1"})
    assert panel =~ "Durable wait, open"
    assert panel =~ "beam_weaver.review.decided"
    assert panel =~ "+# Guide"

    render_click(view, "decide", %{"id" => "BW-1", "decision" => "approve"})
    :ok = Factory.advance(factory, 10)
    assert {:ok, log} = Git.run(repository, ["log", "--format=%s", "-1"])
    assert log == "Add a guide"

    assert %{state: "Delivered", data: %{receipt: "BW-1/project/merge/" <> _}} =
             Stores.fetch(Stores.BeamWeaverOrder, "BW-1")
  end

  defp submit(factory, repository, title, path, text) do
    :ok =
      Factory.submit(factory, :studio, %{
        title: title,
        data: %{repository: repository, path: path, text: text}
      })
  end

  test "the Blueprint is BeamWeaver's flow, and it lowers to a Jido.Flow with the same await" do
    blueprint = BeamWeaver.Blueprint.blueprint()
    flow = Blueprint.flow(blueprint, :work_order)

    assert Blueprint.path(flow) == [
             :ready,
             :open_checkout,
             :plan,
             :implement,
             :check,
             :reviewq,
             :review,
             :deliver,
             :output
           ]

    assert Blueprint.part(blueprint, :foreman).limit == 1
    assert {:ok, lowered} = Lower.flow(blueprint, flow)
    assert {:ok, _} = Jido.Exec.compile(lowered, [])

    assert blueprint |> Lower.source() |> Enum.map_join("\n", & &1.text) =~
             ~s(await "review", event: "beam_weaver.review.decided")
  end

  test "work orders flow through real Git: checkout, commit, review, and fast-forward delivery",
       %{factory: factory, repository: repository} do
    {:ok, start} = Git.head(repository)
    assert [%{msg: "Start the project"}] = Factory.snapshot(factory).branches["project"]

    submit(
      factory,
      repository,
      "Add a release note",
      "notes/release.md",
      "# Release\n\nRun the tests.\n"
    )

    submit(factory, repository, "Add a changelog", "CHANGELOG.md", "# Changelog\n")
    :ok = Factory.advance(factory, 70)

    snapshot = Factory.snapshot(factory)
    assert snapshot.counters[:output] == 2
    assert snapshot.limit == 1

    # The repository has two new commits, in order, with the files of the orders.
    {:ok, log} = Git.run(repository, ["log", "--format=%s", "--reverse"])

    assert String.split(log, "\n") == [
             "Start the project",
             "Add a release note",
             "Add a changelog"
           ]

    assert File.read!(Path.join(repository, "notes/release.md")) ==
             "# Release\n\nRun the tests.\n"

    assert File.read!(Path.join(repository, "CHANGELOG.md")) == "# Changelog\n"
    assert {:ok, ""} = Git.run(repository, ["status", "--porcelain"])

    # The rail shows the real commits, and the store has the receipt.
    {:ok, head} = Git.head(repository)
    assert head != start
    assert List.last(snapshot.branches["project"]).sha == Git.short(head)
    order = Stores.fetch(Stores.BeamWeaverOrder, "BW-2")

    assert %{
             state: "Delivered",
             data: %{
               decision: "approve",
               base: base,
               candidate: ^head,
               receipt: "BW-2/project/merge/" <> _
             }
           } = order

    assert base != start
    assert order.data.patch =~ "+# Changelog"
  end

  test "a failed git diff --check stops the run, and a reject delivers nothing", %{
    factory: factory,
    repository: repository
  } do
    {:ok, start} = Git.head(repository)
    :ok = Factory.gates(factory, :manual)

    submit(
      factory,
      repository,
      "Note with trailing spaces",
      "notes/spaces.md",
      "Trailing spaces.   \n"
    )

    :ok = Factory.advance(factory, 25)

    stopped = Enum.find(Factory.snapshot(factory).items, & &1.stopped)
    assert stopped.node == :check
    assert Factory.item(factory, stopped.id).stop.reason =~ "git diff failed"
    :ok = Factory.discard(factory, stopped.id)

    submit(factory, repository, "Escape", "../escape.md", "x")
    :ok = Factory.advance(factory, 20)
    stopped = Enum.find(Factory.snapshot(factory).items, & &1.stopped)
    assert stopped.node == :implement
    :ok = Factory.discard(factory, stopped.id)

    submit(factory, repository, "A change to reject", "notes/idea.md", "An idea.\n")
    :ok = Factory.advance(factory, 25)
    waiting = Enum.find(Factory.snapshot(factory).items, &(&1.phase == :waiting))
    assert waiting.gate.event == "beam_weaver.review.decided"
    assert waiting.data.patch =~ "+An idea."
    :ok = Factory.decide(factory, waiting.id, %{decision: "reject"})
    :ok = Factory.advance(factory, 10)

    assert Factory.snapshot(factory).counters[:rejected] == 1
    assert {:ok, ^start} = Git.head(repository)
    refute File.exists?(Path.join(repository, "notes/idea.md"))
  end
end
