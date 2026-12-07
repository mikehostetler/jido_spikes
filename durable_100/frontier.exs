defmodule Spike.Frontier do
  alias Runic.Workflow, as: W
  alias Runic.Workflow.Fact

  # Encode only pending activations and joins. Static nodes come from the verified Flow.
  # Retain wait receipts, the input of an open wait and ancestry for root-scoped joins.
  def capture(wf) do
    graph = wf.graph
    pending = Multigraph.edges(graph, by: [:runnable, :matchable, :joined])
    wait_facts = for {_id, %Fact{meta: %{jido_wait_record: true}} = f} <- graph.vertices, do: f

    inputs =
      for f <- wait_facts,
          f.value[:type] == :jido_wait_request,
          input = Map.get(graph.vertices, f.value.input_id),
          input != nil,
          do: input

    facts = Map.new(Enum.map(pending, & &1.v1) ++ wait_facts ++ inputs, &{&1.hash, &1})
    # Ancestry is needed to match join contributions to the same input.
    parents = Enum.reduce(Map.values(facts), %{}, &parents(&1, graph.vertices, facts, &2))

    edges =
      for e <- pending,
          into: %{},
          do:
            {{:edge, e.v1.hash, graph.vertex_identifier.(e.v2), e.label},
             {e.weight, e.properties}}

    acc = Enum.reduce(facts, edges, fn {id, f}, acc -> Map.put(acc, {:fact, id}, f) end)
    Enum.reduce(parents, acc, fn {id, a}, acc -> Map.put(acc, {:parent, id}, a) end)
  end

  defp parents(%{ancestry: {_, parent}}, vs, facts, seen) when not is_nil(parent) do
    case Map.get(vs, parent) do
      %Fact{} = f when not is_map_key(facts, parent) and not is_map_key(seen, parent) ->
        parents(f, vs, facts, Map.put(seen, parent, f.ancestry))

      _ ->
        seen
    end
  end

  defp parents(_, _, _, seen), do: seen

  def restore(base, records) do
    graph =
      Enum.reduce(records, base.graph, fn
        {{:fact, _}, f}, g -> Multigraph.add_vertex(g, f)
        {{:parent, id}, a}, g -> Multigraph.add_vertex(g, struct(Fact, hash: id, ancestry: a))
        _, g -> g
      end)

    Enum.reduce(records, %{base | graph: graph}, fn
      {{:edge, from, to, label}, {weight, props}}, wf ->
        W.draw_connection(
          wf,
          Map.fetch!(graph.vertices, from),
          Map.fetch!(graph.vertices, to),
          label,
          weight: weight,
          properties: props
        )

      _, wf ->
        wf
    end)
  end

  def diff(old, new) do
    added = Map.reject(new, fn {k, v} -> Map.fetch(old, k) == {:ok, v} end)
    {added, Map.keys(old) -- Map.keys(new)}
  end

  def patch(old, {added, removed}), do: Map.merge(Map.drop(old, removed), added)
end

defmodule Spike.Engine do
  alias Runic.Workflow, as: W

  def base(shape, signal) do
    {:ok, wf} = Jido.Exec.compile(Spike.Fixtures.flow(shape), [])
    limit = if shape == :concurrent, do: 3, else: 1
    context = Jido.Durable.Runtime.wait_context(%{signal: signal}, signal.id, nil, 100, limit)
    W.put_run_context(wf, %{_global: context})
  end

  def seed(base), do: W.plan_eagerly(base, Jido.Exec.Fact.local_value(Spike.Fixtures.input()))

  def drive(wf, n, save) do
    {wf, ready} = W.prepare_for_dispatch(wf)

    case ready do
      [] ->
        cond do
          W.is_runnable?(wf) -> drive(wf, n, save)
          Jido.Exec.Runtime.pending_waits(wf) != [] -> {:waiting, wf, n}
          true -> {:done, Jido.Exec.Result.project(wf), n}
        end

      [r | _] ->
        executed = W.execute_runnable(r)
        if executed.status != :completed, do: raise("runnable failed: #{inspect(executed.error)}")
        wf = W.apply_runnable(wf, executed)

        if match?(%{name: "s" <> _}, r.node) do
          save.(n + 1, wf)
          drive(wf, n + 1, save)
        else
          drive(wf, n, save)
        end
    end
  end
end
