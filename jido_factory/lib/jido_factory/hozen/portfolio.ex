defmodule JidoFactory.Hozen.Portfolio do
  @moduledoc """
  The mock portfolio of the Hozen floor: 25 repositories in five districts.

  This is fixed data. No GitHub API is called.
  """

  # The mock portfolio: 25 repositories in five districts. A district is one
  # tag of the portfolio. Each district is one zone of the Blueprint.
  @districts [
    %{
      id: :core,
      name: "Core",
      color: "#4da3ff",
      mode: "maintained",
      at: {2, 1.5},
      repos: ~w(jido jido_action jido_signal jido_ai jido_memory)a
    },
    %{
      id: :workflow,
      name: "Workflow",
      color: "#4cc38a",
      mode: "maintained",
      at: {14, 1.5},
      repos: ~w(jido_htn jido_praxis jido_runtime jido_workspace jido_harness)a
    },
    %{
      id: :connect,
      name: "Connect",
      color: "#f0b23e",
      mode: "maintained",
      at: {26, 1.5},
      repos: ~w(jido_connect jido_connect_github jido_chat jido_adapters jido_ops)a
    },
    %{
      id: :models,
      name: "Models",
      color: "#c9a0ff",
      mode: "maintained",
      at: {8, 20.5},
      repos: ~w(req_llm llmdb llmcatalog tune jido_intelligence)a
    },
    %{
      id: :apps,
      name: "Apps and docs",
      color: "#8b96a8",
      mode: "monitored",
      at: {20, 20.5},
      repos: ~w(jido_docs jidoka jidoka_ui jido_studio jido_lab)a
    }
  ]

  @repos (for district <- @districts, {id, i} <- Enum.with_index(district.repos), into: %{} do
            {x, y} = district.at

            {id,
             %{
               name: to_string(id),
               full: "agentjido/#{id}",
               mode: district.mode,
               color: district.color,
               district: district.name,
               at: {x + i * 2, y}
             }}
          end)

  @doc "The districts of the portfolio."
  def districts, do: @districts

  @doc "The repositories of the portfolio, by source ID."
  def repos, do: @repos
end
