defmodule Spike.RealAPI.ConnectionLoss do
  alias Spike.{DB, Fixtures}
  alias Jido.Durable, as: D
  alias Spike.RealAPI.{Experiment, DataWait}

  # Run only on the disposable private cluster created by run.sh.
  def run(role) do
    "durable_spike_api25" = System.fetch_env!("SPIKE_PG_DATABASE")
    DB.q("CREATE TABLE IF NOT EXISTS lease_fault(marker text PRIMARY KEY)")
    id = "lost-lock-session"
    {:ok, ref} = D.ref(SpikeJido, id)
    :ets.insert(:spike_counts, {:barrier, 1, self()})

    case role do
      "lease-holder" ->
        parent = self()

        {owner, m} =
          spawn_monitor(fn ->
            send(
              parent,
              {:owner_result, D.start(SpikeJido, Fixtures.flow(:effects), Fixtures.signal(id))}
            )
          end)

        first = action(1)

        [[pid]] =
          DB.q("""
          SELECT DISTINCT l.pid FROM pg_locks l JOIN pg_stat_activity a ON a.pid=l.pid
          WHERE l.locktype='advisory' AND l.granted AND a.datname=current_database()
          """).rows

        DB.q("INSERT INTO lease_fault VALUES($1)", ["pid:" <> Integer.to_string(pid)])
        await("replacement_entered")
        :ets.insert(:spike_counts, {:barrier, 2, self()})
        key = Base.url_encode64(DB.encode(D.Ref.execution_id(ref)), padding: false)
        revision = fn -> DB.one("SELECT max(rev) FROM journal WHERE id=$1", [key]) end
        before = revision.()
        send(first, :proceed)

        stale =
          receive do
            {:boundary, _, 2} ->
              kill(owner, m)
              :advanced_to_action_2

            {:owner_result, {:error, {:persistence_failed, :execution_owner_replaced}}} ->
              :rejected_stale_checkpoint

            {:owner_result, other} ->
              raise "unexpected stale result #{inspect(other)}"

            {:DOWN, ^m, :process, ^owner, why} ->
              raise "owner died before result: #{inspect(why)}"
          after
            10_000 -> raise "old owner did not settle"
          end

        after_rev = revision.()

        if System.get_env("API_FAULT_CONTROL") == "1" do
          :advanced_to_action_2 = stale
          true = after_rev > before
        else
          :rejected_stale_checkpoint = stale
          ^before = after_rev
        end

        mark("old_done")

        Experiment.log(%{
          check: "old_writer_after_lease_disconnect",
          mode: "journal25",
          old_writer: stale,
          revision_before: before,
          revision_after: after_rev
        })

      "lease-contender" ->
        [[marker]] =
          DataWait.rows(fn ->
            DB.q("SELECT marker FROM lease_fault WHERE marker LIKE 'pid:%'").rows
          end)

        "pid:" <> backend = marker
        true = DB.one("SELECT pg_terminate_backend($1,5000)", [String.to_integer(backend)])
        {:ok, %{state: :ready}} = D.status(SpikeJido, ref)
        {owner, m} = spawn_monitor(fn -> D.resume(SpikeJido, ref) end)
        _ = action(1)
        mark("replacement_entered")
        await("old_done")
        kill(owner, m)
        :ets.delete(:spike_counts, :barrier)
        {:ok, %{state: :completed}} = D.resume(SpikeJido, ref)
        {:ok, %{n: 100}, [{:effect, 3}, {:effect, 50}, {:effect, 90}]} = D.result(SpikeJido, ref)

        Experiment.log(%{
          check: "replacement_after_lease_disconnect",
          mode: "journal25",
          first_entered: 1,
          recovered: true
        })
    end
  end

  defp action(i) do
    receive do
      {:boundary, pid, ^i} -> pid
    after
      25_000 -> raise "Action barrier missed"
    end
  end

  defp kill(pid, m) do
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^m, :process, ^pid, _} -> :ok
    after
      5000 -> raise "owner survived"
    end
  end

  defp await(marker),
    do:
      DataWait.rows(fn ->
        DB.q("SELECT marker FROM lease_fault WHERE marker=$1", [marker]).rows
      end)

  defp mark(marker), do: DB.q("INSERT INTO lease_fault VALUES($1)", [marker])
end

defmodule Spike.RealAPI.DataWait do
  def rows(f, remaining \\ 300)
  def rows(_, 0), do: raise("other VM did not reach the barrier")

  def rows(f, n) do
    case f.() do
      [] ->
        Process.sleep(100)
        rows(f, n - 1)

      rows ->
        rows
    end
  end
end
