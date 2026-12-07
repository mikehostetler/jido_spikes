defmodule Spike.Repo do
  use Ecto.Repo, otp_app: :jido, adapter: Ecto.Adapters.Postgres
end

defmodule Spike.DB do
  alias Spike.Repo
  def q(sql, args \\ []), do: Ecto.Adapters.SQL.query!(Repo, sql, args, log: false)
  def one(sql, args \\ []), do: q(sql, args).rows |> hd() |> hd()

  def open do
    dir = System.fetch_env!("SPIKE_PG_SOCKET")
    db = System.fetch_env!("SPIKE_PG_DATABASE")
    true = String.starts_with?(db, "durable_spike_")

    {:ok, _} =
      Repo.start_link(
        socket_dir: dir,
        port: 55432,
        username: "spike",
        database: db,
        pool_size: 4,
        log: false,
        parameters: [application_name: "jido_durable_spike"]
      )

    {:ok, :ok} =
      Repo.transaction(fn ->
        # A second VM can start against this private database at the same time.
        q("SELECT pg_advisory_xact_lock(730021707)")

        q(
          "CREATE TABLE IF NOT EXISTS jido_persistence_records(key bytea PRIMARY KEY, value bytea NOT NULL, write_token bytea NOT NULL)"
        )

        q(
          "CREATE TABLE IF NOT EXISTS fact_pages(owner bytea, page int, hashes bytea[] NOT NULL CHECK(cardinality(hashes) BETWEEN 1 AND 32), PRIMARY KEY(owner,page))"
        )

        q(
          "CREATE TABLE IF NOT EXISTS heads(id text PRIMARY KEY, rev int, header bytea, state bytea, receipt bytea)"
        )

        q(
          "CREATE TABLE IF NOT EXISTS journal(id text, rev int, snap boolean NOT NULL, val bytea NOT NULL, PRIMARY KEY(id,rev))"
        )

        q("CREATE INDEX IF NOT EXISTS journal_snap ON journal(id,rev DESC) WHERE snap")

        q(
          "CREATE TABLE IF NOT EXISTS blobs(id text, hash bytea, val bytea NOT NULL, PRIMARY KEY(id,hash))"
        )

        q("""
        CREATE OR REPLACE FUNCTION add_fact_page(k bytea, h bytea) RETURNS void LANGUAGE plpgsql AS $fn$
        DECLARE tail integer; used integer;
        BEGIN
          PERFORM pg_advisory_xact_lock(hashtextextended(encode(k,'hex'),0));
          IF EXISTS(SELECT 1 FROM fact_pages WHERE owner=k AND h=ANY(hashes)) THEN RETURN; END IF;
          SELECT page,cardinality(hashes) INTO tail,used FROM fact_pages WHERE owner=k ORDER BY page DESC LIMIT 1;
          IF tail IS NULL OR used=32 THEN
            INSERT INTO fact_pages VALUES(k,coalesce(tail+1,0),ARRAY[h]);
          ELSE
            UPDATE fact_pages SET hashes=array_append(hashes,h) WHERE owner=k AND page=tail;
          END IF;
        END $fn$
        """)

        :ok
      end)

    :ets.new(:spike_sql, [:named_table, :public, :set])

    :telemetry.attach(
      "durable-spike",
      Repo.config()[:telemetry_prefix] ++ [:query],
      &__MODULE__.query/4,
      nil
    )
  end

  def query(_, _, %{query: sql}, _) when is_binary(sql) do
    type = sql |> String.split(" ", parts: 2) |> hd() |> String.upcase()
    type = if String.starts_with?(sql, "SELECT add_fact_page"), do: "PAGE", else: type
    :ets.update_counter(:spike_sql, type, 1, {type, 0})
  end

  def query(_, _, _, _), do: :ok

  def timed(f) do
    lsn = one("SELECT pg_current_wal_insert_lsn()::text")
    :ets.delete_all_objects(:spike_sql)
    {us, r} = :timer.tc(f)
    queries = Map.new(:ets.tab2list(:spike_sql))

    wal =
      one("SELECT pg_wal_lsn_diff(pg_current_wal_insert_lsn(),$1::text::pg_lsn)::bigint", [lsn])

    {r,
     %{
       us: us,
       wal: wal,
       reads: Map.get(queries, "SELECT", 0),
       writes: Enum.sum(Map.values(Map.take(queries, ["UPDATE", "DELETE", "INSERT", "PAGE"])))
     }}
  end

  def encode(term), do: :erlang.term_to_binary(term, [:deterministic])
  def decode(bytes), do: :erlang.binary_to_term(bytes, [:safe])
  # Test-only server fault. The real checkpoint statement commits. The server then
  # returns SQLSTATE 08007 to the client instead of a successful acknowledgement.
  def install_ack_fault do
    q("""
    CREATE OR REPLACE PROCEDURE spike_lost_ack(stmt text,k text,r int,v bytea,old_rev int,snap boolean)
    LANGUAGE plpgsql AS $fault$
    DECLARE affected integer;
    BEGIN
      IF snap IS NULL THEN
        EXECUTE stmt USING k,r,v,old_rev;
      ELSE
        EXECUTE stmt USING k,r,snap,v;
      END IF;
      GET DIAGNOSTICS affected = ROW_COUNT;
      IF affected <> 1 THEN RAISE EXCEPTION 'checkpoint conflict'; END IF;
      COMMIT;
      RAISE EXCEPTION 'injected missing acknowledgement' USING ERRCODE='08007';
    END $fault$
    """)
  end

  def commit_query(sql, [id, rev, third, fourth] = args) do
    if Process.delete(:inject_server_ack_fault) do
      {value, old, snap} =
        if is_boolean(third), do: {fourth, nil, third}, else: {third, fourth, nil}

      q("CALL spike_lost_ack($1,$2,$3,$4,$5,$6)", [sql, id, rev, value, old, snap])
    else
      q(sql, args)
    end
  end

  def pages(k, h), do: q("SELECT add_fact_page($1,$2)", [k, encode(h)])

  def hashes(k) do
    hashes =
      for [h] <- q("SELECT unnest(hashes) FROM fact_pages WHERE owner=$1 ORDER BY page", [k]).rows,
          do: decode(h)

    {:ok, hashes, if(hashes == [], do: :not_found, else: :present)}
  end
end

defmodule Spike.Adapter do
  @behaviour Jido.Persistence.Store
  alias Jido.Persistence.Ecto, as: Base
  defdelegate validate_options(o), to: Base
  defdelegate get(k, o), to: Base
  defdelegate compare_and_swap(k, c, v, o), to: Base

  def delete(k, o) do
    case :ets.lookup(:spike_counts, :fail_delete) do
      [{:fail_delete, limit}] ->
        if :ets.update_counter(:spike_counts, :deletes, 1, {:deletes, 0}) == limit,
          do: throw(:interrupt_cleanup)

      _ ->
        :ok
    end

    if String.ends_with?(k, ":facts:index") and :persistent_term.get(:spike_paged, false) do
      Spike.DB.q("DELETE FROM fact_pages WHERE owner=$1", [k])
      :ok
    else
      Base.delete(k, o)
    end
  end
end

defmodule Spike.IndexOverlay do
  def load(core, paged) do
    path = Path.join(core, "lib/jido/persistence/continuation_store.ex")
    src = File.read!(path)

    src =
      if paged do
        from = "  defp record_fact_hash(config, id, hash),"
        to = "  defp encode_fact_hash("
        [a, b] = String.split(src, from, parts: 2)
        [_, c] = String.split(b, to, parts: 2)

        String.replace(a, "  @fact_index_write_attempts 8\n", "") <>
          """
            defp record_fact_hash(_config,id,hash) do
              Spike.DB.pages(fact_index_key(id),encode_fact_hash(hash))
              :ok
            end
            defp read_fact_index(_config,id) do
              {:ok, hashes, condition} = Spike.DB.hashes(fact_index_key(id))
              {:ok, decoded} = decode_fact_index({:jido_fact_index,2,hashes})
              {:ok, decoded, condition}
            end
          """ <> to <> c
      else
        src
      end

    Code.compile_string(src, path)
    :persistent_term.put(:spike_paged, paged)
  end
end
