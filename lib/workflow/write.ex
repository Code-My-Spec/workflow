defmodule Workflow.Write do
  @moduledoc """
  The agents' write tool: Alloy's, but a story file (`.code_my_spec/stories/*.yml`)
  is saved only in the story's shape, with the ids it lacks generated, and
  refused where a scenario does not say whether it is enforced, or puts its words
  under any key but `happy_path` or `failure_path`.
  """
  @behaviour Alloy.Tool

  alias Alloy.Tool.Core.Write
  alias Workflow.StoryFile

  @impl true
  defdelegate name, to: Write

  @impl true
  defdelegate concurrent?, to: Write

  @impl true
  defdelegate input_schema, to: Write

  @impl true
  def description,
    do: Write.description() <> " A story file is checked, and given the ids it lacks."

  @impl true
  def execute(%{"file_path" => path, "content" => content} = input, context)
      when is_binary(path) and is_binary(content) do
    if path =~ ~r{(^|/)\.code_my_spec/stories/[^/]+\.yml$} do
      story = content |> StoryFile.read() |> StoryFile.with_ids()

      case refused(story) do
        nil ->
          yaml = StoryFile.yaml(Map.put(story, "kind", "story"))
          Write.execute(%{input | "content" => yaml}, context)

        why ->
          {:error, why}
      end
    else
      Write.execute(input, context)
    end
  end

  def execute(input, context), do: Write.execute(input, context)

  @doc "Why a story (its file's text, or as read) is refused, or nil."
  @spec refused(String.t() | map()) :: String.t() | nil
  def refused("" <> content), do: content |> StoryFile.read() |> refused()

  # A story with no rules yet (a stub) is saved with no `rules:` line at all,
  # so a file without one reads as having none. Seen live: a product manager
  # could not land the stub stories this tool had itself just saved (2026-12-10).
  def refused(story) do
    story = Map.put_new(story, "rules", [])

    if is_list(story["rules"]) and story["title"] not in [nil, ""],
      do: StoryFile.enforce_refused(story) || keys_refused(story),
      else: "Refused: a story file has a `title:` and `rules:`, each rule with scenarios."
  end

  # The server reads a scenario's words only under `happy_path` or `failure_path`.
  # Seen live: stories written with `happy:` and `fails:` read as having no
  # criteria, and their builds stopped (2026-12-06).
  defp keys_refused(story) do
    misnamed =
      for {rule, r} <- Enum.with_index(story["rules"], 1),
          is_map(rule),
          {%{} = scenario, s} <- Enum.with_index(List.wrap(rule["scenarios"]), 1),
          (Map.keys(scenario) -- ["id", "enforce"]) not in [["happy_path"], ["failure_path"]],
          do: "scenario #{s} of rule #{r}"

    if misnamed != [] do
      "Refused: each scenario puts its words under exactly one of `happy_path` (the normal " <>
        "case) or `failure_path` (a way it is refused), with its `enforce`. These do not: " <>
        "#{Enum.join(misnamed, "; ")}. Nothing was written."
    end
  end
end
