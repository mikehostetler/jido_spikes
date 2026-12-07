for file <- ["fixtures", "db", "frontier", "compact"],
    do: Code.require_file(file <> ".exs", __DIR__)

defmodule Spike.Bench do
  alias Spike.{Compact, DB, Fixtures, IndexOverlay}
  alias Jido.Durable, as: D
  alias Jido.Persistence.ContinuationStore, as: C
  @modes [:current, :paged, :rolling, 10, 25]
  @shapes [:serial, :join, :large]

  def run do
    Logger.configure(level: :error)
    for app <- [:postgrex, :ecto_sql, :jido], do: {:ok, _} = Application.ensure_all_started(app)
    DB.open()
    Fixtures.setup()
    core = Path.expand("../../jido_core/jido", __DIR__)
    Code.compiler_options(ignore_module_conflict: true)

    for file <- ["persistence/ecto", "durable/runtime", "durable/operation", "durable"] do
      Code.compile_file(Path.join(core, "lib/jido/#{file}.ex"))
    end

    {:ok, _} =
      Jido.start_link(
        name: SpikeJido,
        namespace: "durable100",
        persistence: {Spike.Adapter, repo: Spike.Repo}
      )

    {:ok, profile} = Jido.Persistence.resolve_config(:inherit, SpikeJido)
    Process.put(:profile, profile)

    modes =
      case System.get_env("SPIKE_MODES") do
        nil -> @modes
        list -> Enum.filter(@modes, &(to_string(&1) in String.split(list, ",")))
      end

    case System.argv() do
      ["api" | args] ->
        Code.require_file("real_api/experiment.exs", __DIR__)
        apply(Spike.RealAPI.Experiment, :run, [args, core])

      ["large-recheck"] ->
        for mode <- modes, mode not in [:current, :paged] do
          for round <- 0..20 do
            IO.puts("Batched payload recovery #{mode} #{round}/20")
            row = sample(mode, :large)

            if round > 0,
              do:
                log(
                  Map.merge(row, %{
                    mode: to_string(mode),
                    shape: :large,
                    sample: round,
                    payload_fetch: "batch"
                  })
                )
          end
        end

      ["concurrent"] ->
        Code.require_file("parallel.exs", __DIR__)

        for mode <- modes do
          IndexOverlay.load(core, mode == :paged)

          for round <- 0..5 do
            row = sample(mode, :concurrent)

            if round > 0,
              do: log(Map.merge(row, %{mode: to_string(mode), shape: :concurrent, sample: round}))
          end
        end

      ["persist-exit"] ->
        settings =
          DB.q("""
          SELECT name,setting FROM pg_settings WHERE name IN
          ('server_version','fsync','synchronous_commit','full_page_writes','wal_compression','autovacuum','checkpoint_timeout','block_size')
          """).rows
          |> Map.new(fn [k, v] -> {k, v} end)

        log(%{
          environment: settings,
          elixir: System.version(),
          otp: System.otp_release(),
          runic: to_string(Application.spec(:runic, :vsn))
        })

        DB.install_ack_fault()

        for mode <- modes do
          IndexOverlay.load(core, mode == :paged)
          reset()

          if mode in [:current, :paged] do
            cut(mode, :effects, "vm-loss-#{mode}", 50)
          else
            :lost_ack =
              fresh(fn ->
                try do
                  Compact.start(mode, :effects, "vm-loss-#{mode}",
                    before: fn
                      50 -> Process.put(:inject_server_ack_fault, true)
                      _ -> :ok
                    end
                  )
                rescue
                  e in Postgrex.Error ->
                    if e.postgres.pg_code != "08007", do: reraise(e, __STACKTRACE__)
                    :lost_ack
                end
              end)
          end

          50 = map_size(Fixtures.counts())
        end

      ["recover-exit"] ->
        for mode <- modes do
          IndexOverlay.load(core, mode == :paged)
          reset()
          id = "vm-loss-#{mode}"
          returned = fresh(fn -> resume(mode, id) end)
          verify_start(mode, returned, :effects)
          check_result(result(mode, id), :effects)
          expected = Map.new(51..100, &{&1, 1})
          ^expected = Fixtures.counts()

          if mode not in [:current, :paged] do
            :ok = Compact.reclaim(id)
            check_result(result(mode, id), :effects)
          end

          cleanup(mode, id)
          log(%{fresh_vm: "passed", mode: to_string(mode), first_action: 51, last_action: 100})
        end

        0 = rows()

      [] ->
        measure_modes(modes, core)
    end
  end

  defp measure_modes(modes, core) do
    repeats = String.to_integer(System.get_env("SPIKE_SAMPLES", "20"))

    for mode <- modes do
      IndexOverlay.load(core, mode == :paged)
      IO.puts("Checking #{mode}")
      proof(mode)
      profile(mode)

      for round <- 0..repeats, shape <- @shapes do
        IO.puts("#{mode} #{shape} round #{round}/#{repeats}")
        row = sample(mode, shape)

        if round > 0,
          do: log(Map.merge(row, %{mode: to_string(mode), shape: shape, sample: round}))
      end
    end
  end

  defp log(row) do
    path = System.fetch_env!("SPIKE_RESULTS")
    File.write!(path, Jason.encode!(row) <> "\n", [:append])
  end

  defp id, do: "run-" <> Base.url_encode64(:crypto.strong_rand_bytes(10), padding: false)
  defp fresh(f), do: Task.async(f) |> Task.await(120_000)
  defp reset, do: :ets.delete_all_objects(:spike_counts)

  def sample(mode, shape) do
    existing_rows = rows()
    reset()
    id = id()
    {r, start} = DB.timed(fn -> fresh(fn -> start(mode, shape, id) end) end)
    verify_start(mode, r, shape)
    {returned, read} = DB.timed(fn -> result(mode, id) end)
    check_result(returned, shape)
    check_counts()
    retained = rows() - existing_rows
    {_, cleanup} = DB.timed(fn -> cleanup(mode, id) end)
    ^existing_rows = rows()
    reset()
    recovery = recovery(mode, shape, 99)
    ^existing_rows = rows()
    %{start: start, result: read, cleanup: cleanup, recovery99: recovery, rows: retained}
  end

  defp rows do
    DB.one(
      "SELECT (SELECT count(*) FROM jido_persistence_records WHERE substring(key from 1 for 15) <> convert_to('jido:namespace:', 'UTF8'))+(SELECT count(*) FROM fact_pages)+(SELECT count(*) FROM heads)+(SELECT count(*) FROM journal)+(SELECT count(*) FROM blobs)"
    )
  end

  defp start(m, :concurrent, id) when m in [:current, :paged] do
    D.start(SpikeJido, Fixtures.flow(:concurrent), Fixtures.signal(id),
      id: id,
      exec_opts: [max_concurrency: 3]
    )
  end

  defp start(m, shape, id) when m in [:current, :paged],
    do: D.start(SpikeJido, Fixtures.flow(shape), Fixtures.signal(id), id: id)

  defp start(m, shape, id), do: Compact.start(m, shape, id)

  defp result(m, id) when m in [:current, :paged] do
    {:ok, ref} = D.ref(SpikeJido, id)
    D.result(SpikeJido, ref)
  end

  defp result(_, id), do: elem(Compact.receipt(id), 0)

  defp cleanup(m, id) when m in [:current, :paged] do
    {:ok, ref} = D.ref(SpikeJido, id)
    :ok = C.collect_committed(SpikeJido, D.Ref.execution_id(ref), Process.get(:profile))
  end

  defp cleanup(_, id), do: Compact.cleanup(id)
  defp verify_start(m, r, _) when m in [:current, :paged], do: {:ok, %{state: :completed}} = r
  defp verify_start(_, r, shape), do: check_result(r, shape)

  defp check_result(r, :effects) do
    {:ok, %{n: 100}, [{:effect, 3}, {:effect, 50}, {:effect, 90}]} = r
  end

  defp check_result(r, shape) do
    expected = Fixtures.expected(shape)
    {:ok, ^expected} = r
  end

  defp check_counts do
    counts = Fixtures.counts()

    if map_size(counts) != 100 or Enum.any?(counts, fn {_, n} -> n != 1 end),
      do: raise("Action counts differ: #{inspect(counts)}")
  end

  defp recovery(m, shape, at) do
    id = id()
    checkpoint = if shape == :concurrent and m not in [:current, :paged], do: at - 2, else: at
    cut(m, shape, id, checkpoint)
    counts = Fixtures.counts()
    ^at = map_size(counts)
    {r, time} = DB.timed(fn -> fresh(fn -> resume(m, id) end) end)
    verify_start(m, r, shape)
    check_result(result(m, id), shape)
    check_counts()
    cleanup(m, id)
    time
  end

  defp cut(m, shape, id, at) when m in [:current, :paged] do
    :ets.insert(:spike_counts, {:barrier, at + 1, self()})
    {owner, mon} = spawn_monitor(fn -> start(m, shape, id) end)

    receive do
      {:boundary, _, _} -> Process.exit(owner, :kill)
      {:DOWN, ^mon, _, _, why} -> raise("owner returned before barrier: #{inspect(why)}")
    after
      60_000 -> raise("Action barrier timed out")
    end

    receive do
      {:DOWN, ^mon, _, _, :killed} -> :ok
    end

    :ets.delete(:spike_counts, :barrier)
    {:ok, ref} = D.ref(SpikeJido, id)
    runner = Jido.Instance.Names.exec_runner(SpikeJido)
    wait_exit(runner, D.Ref.execution_id(ref), 500)
  end

  defp cut(m, shape, id, at) do
    :interrupted =
      fresh(fn ->
        try do
          Compact.start(m, shape, id, after: fn n -> if n == at, do: throw(:interrupted) end)
        catch
          :interrupted -> :interrupted
        end
      end)
  end

  defp wait_exit(r, id, tries) do
    if Runic.Runner.lookup(r, id) do
      if tries == 0, do: raise("worker still active")
      Process.sleep(10)
      wait_exit(r, id, tries - 1)
    end
  end

  defp resume(m, id) when m in [:current, :paged] do
    {:ok, ref} = D.ref(SpikeJido, id)
    D.resume(SpikeJido, ref)
  end

  defp resume(m, id), do: Compact.resume(m, id)

  defp profile(m) when m in [:current, :paged] do
    # Install instrumentation only for the separate untimed index probe.
    DB.q("CREATE UNLOGGED TABLE IF NOT EXISTS probe_index_sizes(bytes int)")
    DB.q("TRUNCATE probe_index_sizes")

    {table, expr, guard} =
      if m == :paged do
        {"fact_pages", "pg_column_size(NEW.hashes)", "true"}
      else
        {"jido_persistence_records", "octet_length(NEW.value)",
         "right(convert_from(NEW.key,'UTF8'),12)=':facts:index'"}
      end

    DB.q(
      "CREATE OR REPLACE FUNCTION count_index() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN INSERT INTO probe_index_sizes VALUES (" <>
        expr <> "); RETURN NULL; END $$"
    )

    DB.q(
      "CREATE TRIGGER count_index AFTER INSERT OR UPDATE ON " <>
        table <> " FOR EACH ROW WHEN (" <> guard <> ") EXECUTE FUNCTION count_index()"
    )

    try do
      reset()
      id = id()
      {:ok, %{state: :completed}} = start(m, :serial, id)

      [[writes, bytes]] =
        DB.q("SELECT count(*),coalesce(sum(bytes),0)::bigint FROM probe_index_sizes").rows

      true = writes > 0 and bytes > 0
      log(%{index_profile: true, mode: to_string(m), writes: writes, bytes: bytes})
      cleanup(m, id)
    after
      DB.q("DROP TRIGGER count_index ON " <> table)
    end
  end

  defp profile(m) do
    for shape <- @shapes do
      reset()
      id = id()

      fresh(fn ->
        Compact.start(m, shape, id,
          after: fn n ->
            if n in [1, 50, 99] do
              flat = Process.get(:checkpoint).flat

              log(%{
                frontier: n,
                mode: to_string(m),
                shape: shape,
                bytes: byte_size(DB.encode(flat)),
                edges: Enum.count(flat, fn {k, _} -> match?({:edge, _, _, _}, k) end)
              })
            end
          end
        )
      end)

      cleanup(m, id)
    end
  end

  defp proof(m) do
    for shape <- [:late, :effects, :join] do
      reset()
      recovery(m, shape, 50)
    end

    reset()
    wait_proof(m)
    reset()

    if m in [:current, :paged] do
      id = id()
      {:ok, _} = start(m, :serial, id)
      :ets.insert(:spike_counts, {:fail_delete, 60})
      {:ok, ref} = D.ref(SpikeJido, id)
      reason = C.collect_committed(SpikeJido, D.Ref.execution_id(ref), Process.get(:profile))
      true = reason != :ok
      true = rows() > 0
      :ets.delete(:spike_counts, :fail_delete)
      cleanup(m, id)
      0 = rows()
    else
      # The stored revision is the only authority after a lost reply.
      # Compare a failure before commit with loss of the reply after commit.
      for position <- [:before, :after] do
        reset()
        id = id()

        :lost =
          fresh(fn ->
            try do
              Compact.start(m, :serial, id, [{position, fn n -> if n == 50, do: throw(:lost) end}])
            catch
              :lost -> :lost
            end
          end)

        check_result(fresh(fn -> resume(m, id) end), :serial)
        expected = if position == :before, do: 2, else: 1
        counts = Fixtures.counts()
        ^expected = Map.fetch!(counts, 50)

        true =
          map_size(counts) == 100 and Enum.all?(Map.delete(counts, 50), fn {_, v} -> v == 1 end)

        cleanup(m, id)
      end
    end

    0 = rows()
    log(%{proof: "passed", mode: to_string(m)})
  end

  defp wait_proof(m) do
    id = id()
    signal = Jido.Signal.new!("spike.approved", %{}, source: "/verify", id: "approve")
    conflict = %{signal | data: %{changed: true}}

    if m in [:current, :paged] do
      {:ok, %{state: :waiting, waits: [%{id: w}], ref: ref}} =
        fresh(fn -> start(m, :wait, id) end)

      {:ok, %{state: :completed}} = fresh(fn -> D.signal(SpikeJido, ref, w, signal) end)
      {:ok, %{state: :completed}} = D.signal(SpikeJido, ref, w, signal)

      {:error, %{details: %{reason: :conflicting_input_id}}} =
        D.signal(SpikeJido, ref, w, conflict)
    else
      {:waiting, _} = fresh(fn -> start(m, :wait, id) end)
      {_, wf, 50} = fresh(fn -> Compact.restore(m, id) end)
      [%{id: w}] = Jido.Exec.Runtime.pending_waits(wf)
      {:ok, i} = Jido.Exec.Wait.input(w, signal)
      {:ok, j} = Jido.Exec.Wait.input(w, conflict)
      check_result(fresh(fn -> Compact.signal(m, id, i) end), :wait)
      check_result(Compact.retry_input(id, i), :wait)
      {:error, :conflicting_input_id} = Compact.retry_input(id, j)
    end

    check_counts()
    check_result(result(m, id), :wait)
    cleanup(m, id)
  end
end

Spike.Bench.run()
