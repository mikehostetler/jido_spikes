defmodule Spike.RealAPI.Experiment do
  alias Spike.{Bench, IndexOverlay}

  @mode %{
    "baseline" => :current,
    "paged" => :paged,
    "rolling" => :rolling,
    "10" => 10,
    "25" => 25,
    "native25" => :current,
    "journal25" => :current
  }
  def run([mode, task], core) when is_map_key(@mode, mode) do
    IndexOverlay.load(core, mode == "paged")
    Code.require_file("../parallel.exs", __DIR__)

    if mode in ["native25", "journal25"] do
      Code.require_file("ownership.exs", __DIR__)
      path = Path.join(__DIR__, "journal.exs")

      if task in ["lease-holder", "lease-contender"] and
           System.get_env("API_FAULT_CONTROL") == "1" do
        # Remove only the SQL writer-token predicate for the negative control.
        [a, b] = :binary.split(File.read!(path), "header=$5 FOR SHARE", [:global])
        Code.compile_string(a <> "$5::bytea IS NOT NULL FOR SHARE" <> b, path)
      else
        Code.require_file(path)
      end

      Code.require_file("install.exs", __DIR__)
      apply(Spike.RealAPI.Install, :load, [core, mode == "journal25"])
    end

    case task do
      role when role in ["lease-holder", "lease-contender"] ->
        Code.require_file("connection_loss.exs", __DIR__)
        apply(Spike.RealAPI.ConnectionLoss, :run, [role])

      "layout" ->
        Code.require_file("layout.exs", __DIR__)
        apply(Spike.RealAPI.Layout, :run, [mode])

      "measure" ->
        measure(mode)

      task ->
        Code.require_file("checks.exs", __DIR__)
        apply(Spike.RealAPI.Checks, :run, [mode, task])
    end
  end

  defp measure(mode) do
    settings =
      Spike.DB.q(
        "SELECT name,setting FROM pg_settings WHERE name IN ('server_version','fsync','synchronous_commit','full_page_writes','autovacuum','checkpoint_timeout','wal_compression')"
      ).rows

    log(%{
      mode: mode,
      settings: Map.new(settings, fn [k, v] -> {k, v} end),
      elixir: System.version(),
      otp: System.otp_release(),
      runic: to_string(Application.spec(:runic, :vsn))
    })

    shapes = [:serial, :large, :join, :concurrent]

    selected =
      case System.get_env("API_SHAPES") do
        nil -> shapes
        list -> Enum.filter(shapes, &(Atom.to_string(&1) in String.split(list, ",")))
      end

    if selected == [], do: raise("No benchmark shape selected")

    for shape <- selected do
      env = if shape == :concurrent, do: "API_CONCURRENT_SAMPLES", else: "API_SAMPLES"

      repeats =
        String.to_integer(
          System.get_env(env, if(shape == :concurrent or mode == "native25", do: "5", else: "20"))
        )

      for round <- 0..repeats do
        IO.puts("#{mode} #{shape} #{round}/#{repeats}")
        row = Bench.sample(Map.fetch!(@mode, mode), shape)
        if round > 0, do: log(Map.merge(row, %{mode: mode, shape: shape, sample: round}))
      end
    end
  end

  def log(row),
    do: File.write!(System.fetch_env!("SPIKE_RESULTS"), Jason.encode!(row) <> "\n", [:append])
end
