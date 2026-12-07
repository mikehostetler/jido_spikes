defmodule Spike.RealAPI.Layout do
  alias Jido.Durable, as: D
  alias Spike.{DB, Fixtures}

  def run(mode) do
    for shape <- [:serial, :large, :join, :concurrent] do
      :ets.delete_all_objects(:spike_counts)
      id = "inspect-layout-#{shape}"
      {:ok, ref} = D.ref(SpikeJido, id)
      key = Spike.RealAPI.Ownership.key(D.Ref.execution_id(ref))
      # The last physical Action cannot finish while SQL inspects the journal.
      :ets.insert(:spike_counts, {:barrier, 100, self()})
      opts = if shape == :concurrent, do: [exec_opts: [max_concurrency: 3]], else: []

      active =
        Task.async(fn -> D.start(SpikeJido, Fixtures.flow(shape), Fixtures.signal(id), opts) end)

      last =
        receive do
          {:boundary, pid, _i} -> pid
        after
          30_000 -> raise "final Action did not enter"
        end

      99 = map_size(Fixtures.counts())
      at_99 = inspect_rows(key)
      send(last, :proceed)
      {:ok, %{state: :completed}} = Task.await(active, 30_000)
      expected = Fixtures.expected(shape)
      {:ok, ^expected} = D.result(SpikeJido, ref)
      final = inspect_rows(key)
      boundary_count = if shape == :concurrent, do: 98, else: 100
      ^boundary_count = final.completed
      true = final.snapshots == Enum.to_list(25..boundary_count//25)
      true = final.ordered

      Spike.RealAPI.Experiment.log(%{
        check: "real_worker_layout",
        mode: mode,
        shape: shape,
        after_99: at_99,
        final: final
      })
    end
  end

  defp inspect_rows(key) do
    rows =
      for [rev, snap, bytes] <-
            DB.q("SELECT rev,snap,val FROM journal WHERE id=$1 ORDER BY rev", [key]).rows do
        {:api_journal, 1, n, _} = DB.decode(bytes)
        {rev, snap, n}
      end

    {last, _, completed} = List.last(rows)
    {rev, _, _} = Enum.find(Enum.reverse(rows), fn {_, snap, _} -> snap end)

    %{
      completed: completed,
      rows: length(rows),
      snapshots: for({_, true, n} <- rows, do: n),
      ordered: Enum.map(rows, &elem(&1, 0)) == Enum.to_list(1..last),
      tail_after_snapshot: last - rev
    }
  end
end
