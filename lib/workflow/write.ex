defmodule Workflow.Write do
  @moduledoc """
  The agents' write tool: Alloy's, but a story file (`.code_my_spec/stories/*.yml`)
  is saved only in the story's shape, with the ids it lacks generated, and
  refused where a scenario does not say whether it is enforced.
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

  def refused(story) do
    if is_list(story["rules"]) and story["title"] not in [nil, ""],
      do: StoryFile.enforce_refused(story),
      else: "Refused: a story file has a `title:` and `rules:`, each rule with scenarios."
  end
end
