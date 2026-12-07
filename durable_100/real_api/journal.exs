defmodule Spike.RealAPI.Journal do
  alias Spike.{DB, Compact, Frontier, Repo}
  alias Jido.Durable.{Execution, Ref, Status}
  alias Spike.RealAPI.Ownership
  alias Jido.Persistence.ContinuationStore, as: Store
  alias Runic.Workflow, as: W
  alias Runic.Workflow.{RunnableCompleted, RunnableFailed, ExecutionUncertain}
  alias Runic.Workflow.Events.FactProduced
  @metadata {:jido_durable, 1, :execution}
  @insert """
  INSERT INTO journal(id,rev,snap,val)
  SELECT $1,$2,$3,$4 FROM
    (SELECT id FROM heads WHERE id=$1 AND header=$5 FOR SHARE) AS owner
  WHERE $2::int=1 OR EXISTS (SELECT 1 FROM journal WHERE id=$1 AND rev=$2::int-1)
  ON CONFLICT DO NOTHING
  """

  defdelegate key(id), to: Ownership

  # Runic flushes full fact values immediately before it hands the stripped batch
  # to append. Stage them in that same worker and acknowledge only the SQL append.
  def stage(id, hash, value) do
    stash = {__MODULE__, :facts, id}
    Process.put(stash, Map.put(Process.get(stash, %{}), hash, value))
    :ok
  end

  def append(profile, id, events, owner) do
    {build, runtime} = Enum.split_with(events, &match?(%Runic.Workflow.ComponentAdded{}, &1))

    cond do
      runtime == [] and build != [] ->
        {:ok, 0}

      true ->
        stash = {__MODULE__, :facts, id}
        facts = Process.get(stash, %{})

        full =
          Enum.map(runtime, fn
            %FactProduced{hash: hash} = e -> %{e | value: Map.fetch!(facts, hash)}
            e -> e
          end)

        cache = {__MODULE__, :mirror, id}
        prior = Process.get(cache) || read_state!(profile, id)

        with {:ok, token} <- Ownership.token(id, owner),
             {:ok, state} <- persist(prior, full, token) do
          Process.put(cache, state)
          Process.delete(stash)
          {:ok, state.rev}
        end
    end
  end

  # Public wait acceptance and timer resolution use the same revision sequence.
  def transition(profile, id, events) do
    with {:ok, token} <- Ownership.token(id, self()),
         {:ok, state} <- persist(read_state!(profile, id), events, token),
         do: {:ok, state.rev}
  end

  def workflow(profile, id) do
    case rows(id) do
      [] -> missing_checkpoint(profile, id)
      tail -> {:ok, read_state!(profile, id, tail).wf |> W.enable_event_emission()}
    end
  end

  # A legacy batch or a legacy count can survive the other write. Refuse to
  # start from scratch until a reader for that format is installed.
  defp missing_checkpoint(profile, id) do
    prefix = "jido:execution:v3:" <> Base.url_encode64(:erlang.term_to_binary(id), padding: false)

    Enum.reduce_while([prefix, prefix <> ":batches:1"], {:error, :not_found}, fn record,
                                                                                 missing ->
      case Jido.Persistence.Store.read(profile.store, record) do
        {:error, :not_found} -> {:cont, missing}
        {:ok, _, _} -> {:halt, {:error, :legacy_checkpoint_requires_reader}}
        other -> {:halt, other}
      end
    end)
  end

  defp rows(id) do
    DB.q(
      """
      SELECT rev,snap,val FROM journal WHERE id=$1 AND rev >=
        coalesce((SELECT max(rev) FROM journal WHERE id=$1 AND snap),1) ORDER BY rev
      """,
      [key(id)]
    ).rows
  end

  defp read_state!(profile, id), do: read_state!(profile, id, rows(id))

  defp read_state!(profile, id, tail) do
    {:ok, exec} = Store.read_fact(profile, id, @metadata)
    :ok = Execution.validate(exec)
    {:ok, base} = Jido.Exec.compile(exec.instruction, [])
    {:ok, flow} = Jido.Flow.Preparation.from_instruction(exec.instruction)

    {rev, count, packed} =
      Enum.reduce(tail, {0, 0, %{}}, fn [r, snap, bytes], {last, _, acc} ->
        true = snap or r == last + 1
        {:api_journal, 1, count, changes} = DB.decode(bytes)
        {r, count, if(snap, do: changes, else: Frontier.patch(acc, changes))}
      end)

    flat = Compact.unpack(packed, key(id))
    wf = Frontier.restore(base, flat)

    wf =
      case flat[:output] do
        nil -> wf
        e -> W.apply_event(wf, e)
      end

    wf = %{
      wf
      | runnable_events: Map.get(flat, :lifecycle, []),
        mapped: Map.get(flat, :mapped, base.mapped)
    }

    %{
      id: id,
      exec: exec,
      names: Map.keys(flow.components) |> MapSet.new(),
      rev: rev,
      count: count,
      flat: flat,
      wf: wf
    }
  end

  defp persist(prev, events, token) do
    wf = W.from_events(events, prev.wf)

    n =
      prev.count +
        Enum.count(events, fn
          %RunnableCompleted{node_hash: hash} ->
            MapSet.member?(prev.names, Map.get(wf.graph.vertices[hash] || %{}, :name))

          _ ->
            false
        end)

    flat = capture(wf)

    if flat == prev.flat and n == prev.count do
      {:ok, %{prev | wf: wf}}
    else
      rev = prev.rev + 1
      snap = div(n, 25) > div(prev.count, 25)
      changes = if snap, do: flat, else: Frontier.diff(prev.flat, flat)
      id = key(prev.id)
      value = {:api_journal, 1, n, Compact.pack(changes, id)}
      bytes = DB.encode(value)
      args = [id, rev, snap, bytes, token]
      fault = if n != prev.count, do: take_fault(prev.exec.ref.id, n)

      with :ok <- write(args, fault) do
        {:ok, %{prev | rev: rev, count: n, flat: flat, wf: wf}}
      end
    end
  end

  defp take_fault(id, n) do
    case :ets.take(:spike_counts, {:journal_fault, id, n}) do
      [{_, fault}] -> fault
      [] -> nil
    end
  end

  defp write(_, :before), do: {:error, {:rejected, :before_checkpoint_commit}}

  defp write(args, {:hold_ack, tester}) do
    with :ok <- write(args, nil) do
      send(tester, {:checkpoint_committed, self()})

      receive do
        :deliver_ack -> :ok
      after
        4_000 -> {:error, :test_ack_timeout}
      end
    end
  end

  defp write([id, rev, snap, bytes, token] = args, fault) do
    result =
      if fault == :after do
        DB.q("CALL api_lost_ack($1,$2,$3,$4,$5,$6)", [@insert | args])
      else
        DB.q(@insert, args)
      end

    case result.num_rows do
      1 ->
        :ok

      0 ->
        case DB.q(
               "SELECT j.snap,j.val FROM heads h LEFT JOIN journal j ON j.id=h.id AND j.rev=$2 WHERE h.id=$1 AND h.header=$3",
               [id, rev, token]
             ).rows do
          [[^snap, ^bytes]] -> :ok
          [] -> {:error, :execution_owner_replaced}
          _ -> {:error, :journal_revision_conflict}
        end
    end
  rescue
    e in Postgrex.Error ->
      pg = e.postgres || %{}

      kind =
        if pg[:code] in [:undefined_table, :undefined_column], do: :rejected, else: :indeterminate

      {:error, {kind, {:postgres, pg[:pg_code]}}}

    e in DBConnection.ConnectionError ->
      {:error, {:indeterminate, {:connection, Exception.message(e)}}}
  end

  def install_fault do
    DB.q("""
    CREATE OR REPLACE PROCEDURE api_lost_ack(stmt text,k text,r int,s boolean,v bytea,token bytea)
    LANGUAGE plpgsql AS $fault$
    DECLARE affected integer;
    BEGIN
      EXECUTE stmt USING k,r,s,v,token;
      GET DIAGNOSTICS affected = ROW_COUNT;
      IF affected <> 1 THEN RAISE EXCEPTION 'checkpoint conflict'; END IF;
      COMMIT;
      RAISE EXCEPTION 'injected missing acknowledgement' USING ERRCODE='08007';
    END $fault$
    """)
  end

  defp capture(wf) do
    pending = W.pending_runnables(wf)

    failures =
      Enum.filter(
        wf.runnable_events,
        &(is_struct(&1, RunnableFailed) or is_struct(&1, ExecutionUncertain))
      )

    flat =
      Frontier.capture(wf)
      |> Map.put(:lifecycle, pending ++ failures)
      |> Map.put(:mapped, wf.mapped)

    case W.results(wf, nil, facts: true)[:result] do
      %W.Fact{} = fact ->
        Map.put(flat, :output, FactProduced.new(fact, producer_label: :produced))

      _ ->
        flat
    end
  end

  # Publish the receipt only after the last graph checkpoint has been confirmed.
  def finish(config, id, ref, wf) do
    status = Status.new(ref, wf)

    if status.state in [:completed, :failed, :uncertain] do
      {:ok, exec} = Store.read_fact(config, id, @metadata)

      inputs =
        for %W.Fact{
              meta: %{jido_wait_record: true},
              value: %{type: :jido_wait_input, input: input}
            } <- W.facts(wf),
            do: input

      payload = DB.encode({exec, status, Jido.Exec.Result.project(wf), inputs})

      with {:ok, token} <- Ownership.token(id, self()) do
        case DB.q("UPDATE heads SET receipt=$2 WHERE id=$1 AND header=$3", [
               key(id),
               payload,
               token
             ]).num_rows do
          1 -> {:ok, status}
          0 -> {:error, :execution_owner_replaced}
        end
      end
    else
      {:ok, status}
    end
  end

  def receipt(_config, ref, kind) do
    case DB.q("SELECT receipt FROM heads WHERE id=$1 AND receipt IS NOT NULL", [
           key(Ref.execution_id(ref))
         ]).rows do
      [] ->
        :open

      [[bytes]] ->
        {exec, status, result, _inputs} = DB.decode(bytes)

        with true <- exec.ref == ref, :ok <- Execution.validate(exec) do
          if kind == :status, do: {:ok, status}, else: result
        else
          false -> {:error, :invalid_execution_checkpoint}
          other -> other
        end
    end
  end

  def with_terminal(exec, run) do
    case Process.get({Ownership, exec.ref}) do
      nil ->
        run.()

      bytes ->
        case DB.decode(bytes) do
          {^exec, status, _, _} -> {:ok, status}
          _ -> {:error, :invalid_execution_checkpoint}
        end
    end
  end

  def terminal_input(exec, input, opts, open) do
    case Process.get({Ownership, exec.ref}) do
      nil ->
        open.()

      bytes ->
        {^exec, status, _, receipts} = DB.decode(bytes)
        now = Keyword.get(opts, :now, System.system_time(:millisecond))

        with :ok <- Jido.Exec.Wait.validate_input(input, now) do
          case Enum.find(receipts, &(&1.id == input.id)) do
            ^input -> :ok
            nil -> rejected(if(status.state == :failed, do: :not_waiting, else: :stale_target))
            _ -> rejected(:conflicting_input_id)
          end
        end
    end
  end

  defp rejected(reason),
    do: {:rejected, Jido.Error.config_error("wait host rejected operation", %{reason: reason})}

  def reclaim(id) do
    {:ok, :ok} =
      Repo.transaction(fn ->
        [[true]] =
          DB.q("SELECT receipt IS NOT NULL FROM heads WHERE id=$1 FOR UPDATE", [key(id)]).rows

        for table <- ["journal", "blobs"],
            do: DB.q("DELETE FROM " <> table <> " WHERE id=$1", [key(id)])

        :ok
      end)

    :ok
  end

  def collect(id) do
    {:ok, :ok} =
      Repo.transaction(fn ->
        for table <- ["heads", "journal", "blobs"],
            do: DB.q("DELETE FROM " <> table <> " WHERE id=$1", [key(id)])

        :ok
      end)

    :ok
  end
end
