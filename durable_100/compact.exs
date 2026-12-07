defmodule Spike.Compact do
  alias Spike.{DB, Engine, Fixtures, Frontier}

  def start(mode, shape, id, hooks \\ []) do
    signal = Fixtures.signal(id)
    base = Engine.base(shape, signal)
    wf = Engine.seed(base)
    state = %{mode: mode, shape: shape, id: id, rev: 0, flat: %{}}
    flat = flatten(state, wf, 0)
    header = {shape, signal, Jido.Flow.Identity.executable_digest(Fixtures.flow(shape))}

    1 =
      DB.q(
        "INSERT INTO heads VALUES ($1,0,$2,$3,NULL) ON CONFLICT DO NOTHING",
        [id, DB.encode(header), DB.encode(flat)]
      ).num_rows

    drive(%{state | flat: flat}, wf, 0, hooks)
  end

  def resume(mode, id, hooks \\ []) do
    {state, wf, n} = restore(mode, id)
    drive(state, wf, n, hooks)
  end

  def restore(mode, id) do
    [[head_rev, header, head, nil]] =
      DB.q("SELECT rev,header,state,receipt FROM heads WHERE id=$1", [id]).rows

    {shape, signal, fingerprint} = DB.decode(header)
    ^fingerprint = Jido.Flow.Identity.executable_digest(Fixtures.flow(shape))

    {rev, flat} =
      if mode == :rolling do
        {head_rev, DB.decode(head)}
      else
        # A single statement pins one MVCC view of the last snapshot and its tail.
        rows =
          DB.q(
            """
            SELECT rev,snap,val FROM journal WHERE id=$1 AND rev >=
            coalesce((SELECT max(rev) FROM journal WHERE id=$1 AND snap),1) ORDER BY rev
            """,
            [id]
          ).rows

        Enum.reduce(rows, {0, DB.decode(head)}, fn [r, snap, bytes], {prev, acc} ->
          true = snap or r == prev + 1
          v = DB.decode(bytes)
          {r, if(snap, do: v, else: Frontier.patch(acc, v))}
        end)
      end

    {n, graph} = Map.pop!(flat, :completed)
    records = if shape == :large, do: unpack(graph, id), else: graph
    wf = Frontier.restore(Engine.base(shape, signal), records)
    {%{mode: mode, shape: shape, id: id, rev: rev, flat: flat}, wf, n}
  end

  defp drive(state, wf, n, hooks) do
    Process.put(:checkpoint, state)

    save = fn next, w ->
      previous = Process.get(:checkpoint)
      call(hooks, :before, next)
      current = persist(previous, w, next)
      Process.put(:checkpoint, current)
      call(hooks, :after, next)
    end

    expected_components = if state.shape == :concurrent, do: 98, else: 100

    case Engine.drive(wf, n, save) do
      {:done, result, ^expected_components} ->
        s = Process.get(:checkpoint)
        terminal(s, result)
        result

      {:waiting, w, n} ->
        s = persist(Process.get(:checkpoint), w, n)
        {:waiting, s.rev}
    end
  end

  def signal(mode, id, input) do
    {s, w, n} = restore(mode, id)
    {:ok, w} = Jido.Durable.Runtime.accept_wait_input(w, input, 200)
    {:ok, w} = Jido.Durable.Runtime.resolve_wait_inputs(w, 200)
    s = persist(s, w, n)
    drive(s, w, n, [])
  end

  defp call(hooks, key, n) do
    if f = hooks[key], do: f.(n)
  end

  defp flatten(s, w, n) do
    flat = Frontier.capture(w)
    flat = if s.shape == :large, do: pack(flat, s.id), else: flat
    Map.put(flat, :completed, n)
  end

  defp persist(s, w, n) do
    flat = flatten(s, w, n)
    rev = s.rev + 1

    if s.mode == :rolling do
      1 =
        DB.commit_query(
          "UPDATE heads SET rev=$2,state=$3 WHERE id=$1 AND rev=$4 AND receipt IS NULL",
          [s.id, rev, DB.encode(flat), s.rev]
        ).num_rows
    else
      snap = rem(rev, s.mode) == 0
      val = if snap, do: flat, else: Frontier.diff(s.flat, flat)

      1 =
        DB.commit_query(
          """
          INSERT INTO journal(id,rev,snap,val)
          SELECT $1,$2,$3,$4 WHERE EXISTS(SELECT 1 FROM heads WHERE id=$1 AND receipt IS NULL)
          AND ($2::int=1 OR EXISTS(SELECT 1 FROM journal WHERE id=$1 AND rev=$2::int-1))
          ON CONFLICT DO NOTHING
          """,
          [s.id, rev, snap, DB.encode(val)]
        ).num_rows
    end

    %{s | rev: rev, flat: flat}
  end

  defp terminal(s, result) do
    receipts = for {{:fact, _}, %{value: %{type: :jido_wait_input, input: i}}} <- s.flat, do: i
    receipt = DB.encode({result, receipts})
    match_rev = if s.mode == :rolling, do: s.rev, else: 0

    1 =
      DB.q(
        "UPDATE heads SET state=NULL,rev=$2,receipt=$3 WHERE id=$1 AND rev=$4 AND receipt IS NULL",
        [s.id, s.rev + 1, receipt, match_rev]
      ).num_rows
  end

  def receipt(id), do: DB.one("SELECT receipt FROM heads WHERE id=$1", [id]) |> DB.decode()

  def retry_input(id, input) do
    {result, receipts} = receipt(id)

    case Enum.find(receipts, &(&1.id == input.id)) do
      ^input -> result
      nil -> {:error, :closed}
      _ -> {:error, :conflicting_input_id}
    end
  end

  # A retained terminal receipt remains readable after its temporary data is reclaimed.
  def reclaim(id) do
    {:ok, :ok} =
      Spike.Repo.transaction(fn ->
        [[true]] = DB.q("SELECT receipt IS NOT NULL FROM heads WHERE id=$1 FOR UPDATE", [id]).rows

        for table <- ["blobs", "journal"],
            do: DB.q("DELETE FROM " <> table <> " WHERE id=$1", [id])

        :ok
      end)

    :ok
  end

  def cleanup(id) do
    {:ok, :ok} =
      Spike.Repo.transaction(fn ->
        for table <- ["blobs", "journal", "heads"],
            do: DB.q("DELETE FROM " <> table <> " WHERE id=$1", [id])

        :ok
      end)
  end

  # Values are local to an execution. The term walker is restricted to fixture data.
  def pack(term, id),
    do:
      walk(term, fn
        b when is_binary(b) and byte_size(b) >= 4096 ->
          case Process.get({:saved_blob, id, b}) do
            nil ->
              hash = :crypto.hash(:sha256, b)
              DB.q("INSERT INTO blobs VALUES ($1,$2,$3) ON CONFLICT DO NOTHING", [id, hash, b])
              Process.put({:saved_blob, id, b}, hash)
              {:spike_blob, hash}

            hash ->
              {:spike_blob, hash}
          end

        v ->
          v
      end)

  @doc false
  def unpack(term, id) do
    hashes = term |> blob_refs(MapSet.new()) |> MapSet.to_list()

    values =
      if hashes == [] do
        %{}
      else
        DB.q("SELECT hash,val FROM blobs WHERE id=$1 AND hash=ANY($2::bytea[])", [id, hashes]).rows
        |> Map.new(fn [hash, bytes] ->
          ^hash = :crypto.hash(:sha256, bytes)
          Process.put({:saved_blob, id, bytes}, hash)
          {hash, bytes}
        end)
      end

    walk(term, fn
      {:spike_blob, hash} -> Map.fetch!(values, hash)
      v -> v
    end)
  end

  defp blob_refs({:spike_blob, hash}, acc), do: MapSet.put(acc, hash)

  defp blob_refs(v, acc) when is_map(v),
    do: :maps.fold(fn _, x, seen -> blob_refs(x, seen) end, acc, v)

  defp blob_refs(v, acc) when is_list(v), do: Enum.reduce(v, acc, &blob_refs/2)
  defp blob_refs(v, acc) when is_tuple(v), do: blob_refs(Tuple.to_list(v), acc)
  defp blob_refs(_, acc), do: acc

  defp walk({:spike_blob, _} = v, f), do: f.(v)
  defp walk(v, f) when is_map(v), do: Map.new(:maps.to_list(v), fn {k, x} -> {k, walk(x, f)} end)
  defp walk(v, f) when is_list(v), do: Enum.map(v, &walk(&1, f))

  defp walk(v, f) when is_tuple(v),
    do: v |> Tuple.to_list() |> Enum.map(&walk(&1, f)) |> List.to_tuple()

  defp walk(v, f), do: f.(v)
end
