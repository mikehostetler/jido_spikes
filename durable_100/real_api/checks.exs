defmodule Spike.RealAPI.Checks do
  alias Jido.Durable, as: D
  alias Spike.{DB, Fixtures}
  alias Spike.RealAPI.Experiment

  def run(mode, "public-contracts") do
    core = Path.expand("../../../jido_core/jido", __DIR__)
    path = Path.join(core, "test/jido/durable/api_test.exs")

    source =
      File.read!(path)
      |> String.replace(
        "use Jido.Test.Case, async: false",
        "use ExUnit.Case, async: false\n  import Jido.Test.Case, only: [signal: 2]"
      )
      |> String.replace("  setup c do", "  setup do")
      |> String.replace(
        "    table = Module.concat(__MODULE__, Store)",
        "    bare = String.to_atom(\"bare_\" <> Integer.to_string(System.unique_integer([:positive])))
    start_supervised!({Jido,name: bare},id: bare)"
      )
      |> String.replace(
        "{Jido.Persistence.ETS, table: table}",
        "{Spike.Adapter,repo: Spike.Repo}"
      )
      |> String.replace("%{bare_jido: c.jido, jido: jido}", "%{bare_jido: bare, jido: jido}")
      |> String.replace(
        "  test \"a checkpointed halt",
        "  @tag legacy_layout: true\n  test \"a checkpointed halt"
      )

    ExUnit.start(
      autorun: false,
      exclude: if(mode == "journal25", do: [:legacy_layout], else: []),
      seed: 0
    )

    Code.compile_string(source, "postgres_public_contracts.exs")
    %{failures: 0, total: 10, excluded: skipped} = ExUnit.run()

    Experiment.log(%{
      check: "upstream_public_api_contracts",
      mode: mode,
      passed: 10 - skipped,
      excluded: skipped
    })
  end

  def run(mode, "contracts") do
    # Reuse the real operation tests with their original assertions and clocks.
    # Two tests inspect the previous on-disk batch format directly.
    core = Path.expand("../../../jido_core/jido", __DIR__)
    src = File.read!(Path.join(core, "test/jido/durable/operation_test.exs"))

    src =
      String.replace(
        src,
        ~s(use Covenant.Case, component: "jido.durable", async: false),
        "use ExUnit.Case, async: false"
      )

    src =
      String.replace(
        src,
        "{Jido.Persistence.ETS, table: Module.concat(__MODULE__, Store)}",
        "{Spike.Adapter, repo: Spike.Repo}"
      )

    src = String.replace(src, "  alias Jido.Persistence.Store\n", "")

    src =
      String.replace(src, "Store.read(", "Jido.Persistence.Store.read(")
      |> String.replace("Store.delete(", "Jido.Persistence.Store.delete(")

    for title <- ["reads committed batches", "status and result leave"], reduce: src do
      source ->
        String.replace(
          source,
          "  test \"" <> title,
          "  @tag legacy_layout: true\n  test \"" <> title
        )
    end
    |> then(fn source ->
      ExUnit.start(
        autorun: false,
        exclude: if(mode == "journal25", do: [:legacy_layout], else: []),
        seed: 0
      )

      Code.compile_string(source, "postgres_operation_contracts.exs")
      %{failures: 0, total: 9, excluded: skipped} = ExUnit.run()

      Experiment.log(%{
        check: "upstream_operation_contracts",
        mode: mode,
        passed: 9 - skipped,
        excluded: skipped
      })
    end)

    if mode == "journal25", do: in_flight_deadline()
    # Replay additional Flow shapes and wait-input receipts through the public API.
    for shape <- [:late, :effects] do
      :ets.delete_all_objects(:spike_counts)
      input = Fixtures.signal("contract-#{mode}-#{shape}")
      {:ok, %{ref: ref, state: :completed}} = D.start(SpikeJido, Fixtures.flow(shape), input)
      assert_result(ref, shape)
      {:ok, %{state: :completed}} = D.start(SpikeJido, Fixtures.flow(shape), input)
      {:ok, %{state: :completed}} = D.resume(SpikeJido, ref)
      true = Fixtures.counts() == Map.new(1..100, &{&1, 1})
    end

    :ets.delete_all_objects(:spike_counts)

    initial = Fixtures.signal("wait-contract-#{mode}")

    {:ok, %{state: :waiting, ref: ref, waits: [%{id: w}]}} =
      D.start(SpikeJido, Fixtures.flow(:wait), initial)

    signal = Jido.Signal.new!("spike.approved", %{}, source: "/checks", id: "grant")
    {:ok, %{state: :completed}} = D.signal(SpikeJido, ref, w, signal)
    {:ok, %{state: :completed}} = D.signal(SpikeJido, ref, w, signal)

    {:error, %{details: %{reason: :conflicting_input_id}}} =
      D.signal(SpikeJido, ref, w, %{signal | data: %{changed: true}})

    if mode == "journal25" do
      execution_id = D.Ref.execution_id(ref)
      :ok = apply(Spike.RealAPI.Journal, :reclaim, [execution_id])
      k = Base.url_encode64(DB.encode(execution_id), padding: false)
      0 = DB.one("SELECT count(*) FROM journal WHERE id=$1", [k])
      {:ok, %{state: :completed}} = D.start(SpikeJido, Fixtures.flow(:wait), initial)
      {:ok, %{state: :completed}} = D.resume(SpikeJido, ref)
      {:ok, %{state: :completed}} = D.status(SpikeJido, ref)
      assert_result(ref, :wait)
      {:ok, %{state: :completed}} = D.signal(SpikeJido, ref, w, signal)

      {:error, %{details: %{reason: :conflicting_input_id}}} =
        D.signal(SpikeJido, ref, w, %{signal | data: %{changed: true}})

      {:error, %{details: %{reason: :stale_target}}} =
        D.signal(SpikeJido, ref, w, %{signal | id: "new-input"})

      0 = DB.one("SELECT count(*) FROM journal WHERE id=$1", [k])
      Experiment.log(%{check: "terminal_api_after_journal_reclamation", mode: mode, passed: true})
    end

    true = Fixtures.counts() == Map.new(1..100, &{&1, 1})
    Experiment.log(%{check: "idempotent_start_resume_signal", mode: mode, passed: true})
  end

  def run("baseline", "seed-legacy") do
    {:ok, %{state: :completed}} =
      D.start(SpikeJido, Fixtures.flow(:effects), Fixtures.signal("legacy-on-disk"))
  end

  def run("journal25", "verify-legacy") do
    {:ok, ref} = D.ref(SpikeJido, "legacy-on-disk")
    {:error, :legacy_checkpoint_requires_reader} = D.resume(SpikeJido, ref)
    {:error, :legacy_checkpoint_requires_reader} = D.result(SpikeJido, ref)
    true = Fixtures.counts() == %{}

    Experiment.log(%{
      mode: "journal25",
      check: "legacy_ref_refused_without_reexecution",
      passed: true
    })
  end

  def run(mode, "persist") do
    if mode == "journal25", do: apply(Spike.RealAPI.Journal, :install_fault, [])
    if mode == "baseline", do: baseline_fault_adapter()

    for {at, point} <- faults(mode) do
      :ets.delete_all_objects(:spike_counts)
      id = "fault-#{mode}-#{at}-#{point}"
      signal = Fixtures.signal(id)

      if mode == "journal25" do
        :ets.insert(:spike_counts, {{:journal_fault, id, at}, point})
      else
        :ets.insert(:spike_counts, {:baseline_fault, at})
      end

      {:error, reason} = D.start(SpikeJido, Fixtures.flow(:effects), signal)

      if point == :after do
        {:persistence_failed, {:indeterminate, {:postgres, "08007"}}} = reason
      end

      true = inspect(reason) =~ if point == :before, do: "before_checkpoint_commit", else: "08007"
      true = Fixtures.counts() == Map.new(1..at, &{&1, 1})
      {:ok, ref} = D.ref(SpikeJido, id)
      {:ok, %{state: :ready}} = D.status(SpikeJido, ref)

      if mode == "journal25" do
        key = Base.url_encode64(DB.encode(D.Ref.execution_id(ref)), padding: false)

        states =
          for [snap, data] <-
                DB.q("SELECT snap,val FROM journal WHERE id=$1 ORDER BY rev", [key]).rows do
            {:api_journal, 1, count, _} = DB.decode(data)
            {snap, count}
          end

        expected = if point == :before, do: at - 1, else: at
        {_, ^expected} = List.last(states)
        true = for({true, n} <- states, do: n) == Enum.to_list(25..expected//25)
      end

      Experiment.log(%{
        check: "stopped_on_checkpoint_error",
        mode: mode,
        action: at,
        fault: point,
        code: inspect(reason),
        executed: map_size(Fixtures.counts())
      })
    end
  end

  def run(mode, "recover") do
    for {at, point} <- faults(mode) do
      :ets.delete_all_objects(:spike_counts)
      {:ok, ref} = D.ref(SpikeJido, "fault-#{mode}-#{at}-#{point}")
      {:ok, %{state: :completed}} = D.resume(SpikeJido, ref)
      assert_result(ref, :effects)
      first = if point == :before, do: at, else: at + 1
      true = Fixtures.counts() == Map.new(first..100, &{&1, 1})

      Experiment.log(%{
        check: "fresh_vm_resume",
        mode: mode,
        action: at,
        fault: point,
        first: first,
        last: 100,
        effects: [3, 50, 90]
      })
    end
  end

  def run(mode, role) when role in ["holder", "contender"] do
    DB.q(
      "CREATE TABLE IF NOT EXISTS cross_owner(mode text, marker text, PRIMARY KEY(mode,marker))"
    )

    id = "two-vms-#{mode}"
    {:ok, ref} = D.ref(SpikeJido, id)
    :ets.insert(:spike_counts, {:barrier, 1, self()})

    case role do
      "holder" ->
        {owner, monitor} =
          spawn_monitor(fn ->
            D.start(SpikeJido, Fixtures.flow(:effects), Fixtures.signal(id))
          end)

        action =
          receive do
            {:boundary, pid, 1} -> pid
          after
            30_000 -> raise "no first Action"
          end

        mark(mode, "ready")
        await(mode, "contested", 500)
        kill_and_wait(owner, monitor)
        false = Process.alive?(action) && await_death(action)
        mark(mode, "released")

      "contender" ->
        await(mode, "ready", 500)
        parent = self()

        {owner, monitor} =
          spawn_monitor(fn -> send(parent, {:contended, D.resume(SpikeJido, ref)}) end)

        outcome =
          receive do
            {:contended, {:error, :execution_busy}} ->
              :busy

            {:boundary, _pid, 1} ->
              kill_and_wait(owner, monitor)
              :duplicate_entry

            {:contended, other} ->
              raise("unexpected contention result #{inspect(other)}")
          after
            20_000 -> raise "competing operation hung"
          end

        mark(mode, "contested")
        await(mode, "released", 500)
        if mode == "journal25", do: true = outcome == :busy
        :ets.delete(:spike_counts, :barrier)
        {:ok, %{state: :completed}} = D.resume(SpikeJido, ref)
        assert_result(ref, :effects)

        Experiment.log(%{
          check: "independent_vm_ownership",
          mode: mode,
          contended: outcome,
          takeover: "completed"
        })
    end
  end

  defp in_flight_deadline do
    # Stop a first owner at the next Action. This gives the test a known prefix.
    id = "delayed-checkpoint-reply"
    {:ok, ref} = D.ref(SpikeJido, id)
    :ets.delete_all_objects(:spike_counts)
    :ets.insert(:spike_counts, {:barrier, 50, self()})

    {owner, mon} =
      spawn_monitor(fn -> D.start(SpikeJido, Fixtures.flow(:effects), Fixtures.signal(id)) end)

    a =
      receive do
        {:boundary, pid, 50} -> pid
      after
        10_000 -> raise "setup barrier missed"
      end

    key = Base.url_encode64(DB.encode(D.Ref.execution_id(ref)), padding: false)

    read_journal = fn ->
      DB.q("SELECT rev,md5(val) FROM journal WHERE id=$1 ORDER BY rev", [key]).rows
    end

    before = read_journal.()

    registration =
      Jido.Instance.RuntimeStore.fetch(
        SpikeJido,
        Jido.Persistence.ContinuationStore,
        D.Ref.execution_id(ref)
      )

    {:ok, {^owner, _}} = registration
    {:ok, %{state: :running}} = D.status(SpikeJido, ref)
    {:error, _} = D.result(SpikeJido, ref)
    ^before = read_journal.()

    ^registration =
      Jido.Instance.RuntimeStore.fetch(
        SpikeJido,
        Jido.Persistence.ContinuationStore,
        D.Ref.execution_id(ref)
      )

    kill_and_wait(owner, mon)
    await_death(a)
    :ets.delete(:spike_counts, :barrier)
    :ets.insert(:spike_counts, {{:journal_fault, id, 50}, {:hold_ack, self()}})
    started = System.monotonic_time(:millisecond)
    active = Task.async(fn -> D.resume(SpikeJido, ref, operation_timeout: 900) end)

    worker =
      receive do
        {:checkpoint_committed, pid} -> pid
      after
        2_000 -> raise "commit barrier missed"
      end

    Process.sleep(max(started + 1000 - System.monotonic_time(:millisecond), 0))
    send(worker, :deliver_ack)
    {:error, %{details: %{reason: :timeout, retry: true}}} = Task.await(active)
    true = Fixtures.counts() == Map.new(1..50, &{&1, 1})
    {:ok, %{state: :completed}} = D.resume(SpikeJido, ref)
    true = Fixtures.counts() == Map.new(1..100, &{&1, 1})
    assert_result(ref, :effects)

    Experiment.log(%{
      check: "deadline_during_committed_checkpoint",
      mode: "journal25",
      last_at_timeout: 50,
      resumed_at: 51,
      reads_preserved_journal_and_owner: true
    })
  end

  defp mark(mode, m), do: DB.q("INSERT INTO cross_owner VALUES($1,$2)", [mode, m])
  defp await(_, _, 0), do: raise("other VM timed out")

  defp await(mode, m, n) do
    if DB.one("SELECT count(*) FROM cross_owner WHERE mode=$1 AND marker=$2", [mode, m]) == 0 do
      Process.sleep(100)
      await(mode, m, n - 1)
    end
  end

  defp kill_and_wait(owner, mon) do
    Process.exit(owner, :kill)

    receive do
      {:DOWN, ^mon, :process, ^owner, :killed} -> :ok
    after
      10_000 -> raise "owner survived"
    end
  end

  defp await_death(pid) do
    m = Process.monitor(pid)

    receive do
      {:DOWN, ^m, :process, ^pid, _} -> false
    after
      5_000 -> raise "old Action survived"
    end
  end

  defp faults("baseline"), do: [{50, :after}, {51, :after}]
  defp faults("journal25"), do: [{50, :after}, {51, :after}, {50, :before}, {51, :before}]

  defp assert_result(ref, :effects) do
    {:ok, %{n: 100}, [{:effect, 3}, {:effect, 50}, {:effect, 90}]} = D.result(SpikeJido, ref)
  end

  defp assert_result(ref, shape) do
    expected = Fixtures.expected(shape)
    {:ok, ^expected} = D.result(SpikeJido, ref)
  end

  defp baseline_fault_adapter do
    path = Path.expand("../db.exs", __DIR__)
    [_, adapter] = String.split(File.read!(path), "defmodule Spike.Adapter do", parts: 2)
    [body, _] = String.split(adapter, "defmodule Spike.IndexOverlay do", parts: 2)

    src =
      String.replace(body, "  defdelegate compare_and_swap(k, c, v, o), to: Base", """
        def compare_and_swap(k,c,v,o) do
          result = Base.compare_and_swap(k,c,v,o)
          with :ok <- result,
               [{:baseline_fault,at}] <- :ets.lookup(:spike_counts,:baseline_fault),
               true <- String.starts_with?(k,"jido:execution:v3:") and length(String.split(k,":")) == 4,
               true <- map_size(Spike.Fixtures.counts()) == at do
            :ets.delete(:spike_counts,:baseline_fault)
            {:error, {:postgres, "08007"}}
          else
            _ -> result
          end
        end
      """)

    Code.compile_string("defmodule Spike.Adapter do" <> src, path)
  end
end
