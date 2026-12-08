defmodule Workflow.Read do
  @moduledoc """
  The agents' file read: Alloy's, taking `offset` and `limit` given as the
  number's text ("55"), which it refused (seen in the auction drill, four times).
  """
  @behaviour Alloy.Tool

  alias Alloy.Tool.Core.Read

  @impl true
  def name, do: Read.name()

  @impl true
  def description, do: Read.description()

  @impl true
  def input_schema, do: Read.input_schema()

  @impl true
  def max_result_chars, do: Read.max_result_chars()

  @impl true
  def execute(input, context) do
    input = Enum.reduce(~w(offset limit), input, &number/2)
    Read.execute(input, context)
  end

  defp number(key, input) do
    with "" <> text <- input[key],
         {n, ""} <- Integer.parse(String.trim(text)) do
      Map.put(input, key, n)
    else
      _as_given -> input
    end
  end
end
