defmodule JidoFactory.Saves do
  @moduledoc """
  The save file of one floor: the published Blueprint, the draft, the notes,
  and the evolution records. A save is one JSON file. It has a name, because
  the ID of a factory changes at each start.
  """

  def dir, do: Application.get_env(:jido_factory, :saves_dir, "saves")
  def path(name), do: Path.join(dir(), "#{name}.json")

  @doc "Reads a save. Returns a map with string keys, or nil."
  def read(nil), do: nil

  def read(name) do
    with {:ok, text} <- File.read(path(name)),
         {:ok, %{} = map} <- Jason.decode(text) do
      # A Blueprint from JSON needs its step IDs as atoms. A save lists the IDs that a draft made.
      for id <- map["atoms"] || [], is_binary(id) and byte_size(id) < 64, do: String.to_atom(id)
      map
    else
      _ -> nil
    end
  end

  def write(nil, _map), do: :ok

  def write(name, map) do
    File.mkdir_p!(dir())
    File.write!(path(name), Jason.encode!(map, pretty: true))
  end

  @doc "The published Blueprint of a save as JSON, or nil."
  def blueprint_json(name) do
    case read(name) do
      %{"blueprint" => json} when is_binary(json) -> json
      _ -> nil
    end
  end

  def delete(name), do: File.rm(path(name))
end
