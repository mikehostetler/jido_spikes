defmodule JidoFactory.Catalog do
  @moduledoc """
  The parts that a person can put in a designed factory.

  The stations are in a `Jido.Catalog`: each entry is an ID, a version, and
  an Action module. The designer resolves a station by its Catalog reference.
  """

  alias JidoFactory.Work

  @stations [
    Work.Normalize,
    Work.Validate,
    Work.RedactEmails,
    Work.WordCount,
    Work.Keywords,
    Work.Summarize,
    Work.Slug,
    Work.Checksum
  ]

  @doc """
  The `Jido.Catalog` of station Actions. Each Action module gives its own
  Catalog manifest, with the `id:` and `vsn:` from its `use Jido.Action`.
  """
  def catalog do
    targets =
      Map.new(@stations, fn module ->
        %{id: id, vsn: vsn} =
          Enum.find(module.__jido_catalog_manifest__(), &(&1[:target] == module))

        {{id, vsn}, module}
      end)

    Jido.Catalog.from_targets!(__MODULE__, :jido_factory, targets)
  end

  @doc "The palette: one entry for each station in the Catalog."
  def stations do
    catalog()
    |> Jido.Catalog.list()
    |> Enum.filter(&(&1.target in @stations))
    |> Enum.map(fn entry ->
      %{
        id: entry.id,
        vsn: entry.vsn,
        module: entry.target,
        name: label(entry.target),
        description: entry.target.description()
      }
    end)
    |> Enum.sort_by(fn entry -> Enum.find_index(@stations, &(&1 == entry.module)) end)
  end

  @doc "Resolves a Catalog reference to its Action module."
  def resolve(id, vsn \\ 1) do
    case Jido.Catalog.get(catalog(), id, vsn) do
      %{target: module} -> {:ok, module}
      nil -> {:error, :not_in_catalog}
    end
  end

  def label(module),
    do:
      module
      |> Module.split()
      |> List.last()
      |> String.replace(~r/([a-z])([A-Z])/, "\\1 \\2")
      |> String.capitalize()
end
