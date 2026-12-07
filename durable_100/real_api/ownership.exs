defmodule Spike.RealAPI.Leases do
  use Ecto.Repo, otp_app: :jido, adapter: Ecto.Adapters.Postgres
end

defmodule Spike.RealAPI.Ownership do
  alias Spike.RealAPI.Leases

  def key(id), do: Base.url_encode64(Spike.DB.encode(id), padding: false)

  def start do
    opts = [
      socket_dir: System.fetch_env!("SPIKE_PG_SOCKET"),
      port: 55432,
      username: "spike",
      database: System.fetch_env!("SPIKE_PG_DATABASE"),
      pool_size: 4,
      log: false
    ]

    {:ok, _} = Leases.start_link(opts)
    :ets.new(__MODULE__, [:named_table, :public, :set])

    :telemetry.attach(
      "durable-api-lease",
      Leases.config()[:telemetry_prefix] ++ [:query],
      &Spike.DB.query/4,
      nil
    )
  end

  # Keep the session lock on one dedicated connection. Publish the new writer
  # token on that same connection, in autocommit, before any worker can start.
  def run(ref, operation) do
    execution = Jido.Durable.Ref.execution_id(ref)
    id = key(execution)

    Leases.checkout(
      fn ->
        if acquire(id, 10) do
          try do
            token = :crypto.strong_rand_bytes(16)

            [[receipt]] =
              lease_query!(
                "INSERT INTO heads(id,header) VALUES($1,$2) ON CONFLICT(id) DO UPDATE SET header=EXCLUDED.header RETURNING receipt",
                [id, token]
              ).rows

            Process.put({__MODULE__, ref}, receipt)

            :ets.insert(__MODULE__, {execution, self(), token})
            result = operation.()

            if match?({:error, _}, result) do
              Spike.DB.q(
                "DELETE FROM heads WHERE id=$1 AND header=$2 AND receipt IS NULL AND NOT EXISTS(SELECT 1 FROM journal WHERE id=$1)",
                [id, token]
              )
            end

            result
          after
            Process.delete(Spike.RealAPI.Boundary)
            Process.delete({__MODULE__, ref})
            :ets.match_delete(__MODULE__, {execution, self(), :_})
            unlock(id)
          end
        else
          {:error, :execution_busy}
        end
      end,
      timeout: :infinity
    )
  end

  def token(id, owner) do
    case :ets.lookup(__MODULE__, id) do
      [{^id, ^owner, token}] -> {:ok, token}
      _ -> {:error, :execution_owner_replaced}
    end
  end

  defp unlock(id) do
    lease_query!("SELECT pg_advisory_unlock(hashtextextended($1,0))", [id])
  rescue
    # PostgreSQL drops session locks when the backend disconnects.
    _e in [DBConnection.ConnectionError, Postgrex.Error] -> :ok
  end

  defp lease_query!(sql, args), do: Ecto.Adapters.SQL.query!(Leases, sql, args, log: false)

  # A dead caller can leave a short gap before its connection rolls back.
  # Keep a finite grace period for that release. A live contender returns busy.
  defp acquire(id, budget) do
    lock =
      Ecto.Adapters.SQL.query!(
        Leases,
        "SELECT pg_try_advisory_lock(hashtextextended($1,0))",
        [id],
        log: false
      )

    cond do
      lock.rows == [[true]] ->
        true

      budget == 0 ->
        false

      true ->
        Process.sleep(5)
        acquire(id, budget - 1)
    end
  end
end
