defmodule Workflow.Bash do
  @moduledoc """
  The agents' shell: Alloy's, with a time limit that fits a test run. Seen in
  the auction drill (2026-12-07): nearly every first `mix test` died at Alloy's
  10 second default, a limit given as a string was ignored without a word, and
  the agent's own 120 second tool limit cut longer ones whatever was asked.
  """
  @behaviour Alloy.Tool

  alias Alloy.Tool.Core.Bash

  @default 120_000
  @max 600_000

  @doc "What an agent's run allows one tool call: the shell's longest, and room to end it."
  @spec tool_timeout() :: pos_integer()
  def tool_timeout, do: @max + 30_000

  @impl true
  def name, do: Bash.name()

  @impl true
  def concurrent?, do: Bash.concurrent?()

  @impl true
  def max_result_chars, do: Bash.max_result_chars()

  @impl true
  def description,
    do:
      Bash.description() <>
        " It is killed after `timeout` milliseconds: 2 minutes when you give none, 10 " <>
        "minutes at most. Give a test run or a build the time it needs the first time. " <>
        "Nothing runs longer than 10 minutes: cut a longer job into parts."

  @impl true
  def input_schema do
    schema = Bash.input_schema()
    limit = "Milliseconds before it is killed (default: #{@default}, maximum: #{@max})"

    %{
      schema
      | properties:
          Map.put(schema.properties, :timeout, %{
            type: "integer",
            description: limit,
            default: @default
          })
    }
  end

  @impl true
  def execute(input, context),
    do: Bash.execute(Map.put(input, "timeout", limit(input["timeout"])), context)

  defp limit(ms) when is_integer(ms) and ms > 0, do: min(ms, @max)

  defp limit("" <> ms) do
    case Integer.parse(String.trim(ms)) do
      {ms, ""} when ms > 0 -> min(ms, @max)
      _not_a_number -> @default
    end
  end

  defp limit(_none), do: @default
end
