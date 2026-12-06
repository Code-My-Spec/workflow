defmodule Workflow.ReorderBacklog do
  @moduledoc """
  The product manager's tool for grooming: sets the order of the project's
  backlog on the server (its `reorder_backlog`, over the loop's line) and
  answers with the backlog in its new order. An empty `order` changes nothing
  and reads the backlog as it stands.
  """
  @behaviour Alloy.Tool

  @impl true
  def name, do: "reorder_backlog"

  @impl true
  def concurrent?, do: false

  @impl true
  def description,
    do:
      "Sets the order of the project's backlog: the things named come first, in the order " <>
        "given, and the rest keep their order after them. Each pull takes the top. Answers " <>
        "with the backlog in its new order. Give an empty `order` to read it as it stands."

  @impl true
  def input_schema,
    do: %{
      type: "object",
      properties: %{
        order: %{
          type: "array",
          items: %{type: "string"},
          description: "Story names, journey slugs and issue ids, first to last."
        }
      },
      required: ["order"]
    }

  @impl true
  def execute(%{"order" => order}, _context) when is_list(order) do
    case Workflow.Server.call("reorder_backlog", %{"order" => order}) do
      {:ok, %{"entries" => entries}} -> {:ok, Jason.encode!(entries)}
      {:ok, reply} -> {:ok, Jason.encode!(reply)}
      {:error, %{"reason" => reason}} -> {:error, "The server refused: #{reason}"}
      {:error, why} -> {:error, "The server did not answer: #{inspect(why)}"}
    end
  end

  def execute(_input, _context), do: {:error, "`order` is a list of names, first to last."}
end
