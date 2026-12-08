defmodule Workflow.QueueTools do
  @moduledoc """
  The product manager's tools on the project's queue, which lives on the
  server: each asks the server over the loop's line (`list_queue`,
  `update_queue_entry`, `delete_queue_entry`, `pull_in`) and answers with what it said.
  The server decides what is allowed: an entry a loop has pulled is not
  removed or changed, only stopped.
  """

  @doc "Asks the server `event` with `args`; the reply as a tool's answer."
  @spec ask(String.t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def ask(event, args) do
    case Workflow.Server.call(event, args) do
      {:ok, %{"entries" => entries}} -> {:ok, Jason.encode!(entries)}
      {:ok, %{"entry" => entry}} -> {:ok, Jason.encode!(entry)}
      {:ok, reply} -> {:ok, Jason.encode!(reply)}
      {:error, %{"reason" => reason}} -> {:error, "The server refused: #{reason}"}
      {:error, why} -> {:error, "The server did not answer: #{inspect(why)}"}
    end
  end

  defmodule List do
    @moduledoc "Reads the project's queue from the server."
    @behaviour Alloy.Tool

    @impl true
    def name, do: "list_queue"

    @impl true
    def concurrent?, do: false

    @impl true
    def description,
      do:
        "The project's queue, in order: each entry's id, kind, status, the ids it waits on " <>
          "(`after`) and the loop that pulled it (`claimed_by`, empty when none has)."

    @impl true
    def input_schema, do: %{type: "object", properties: %{}, required: []}

    @impl true
    def execute(_input, _context), do: Workflow.QueueTools.ask("list_queue", %{})
  end

  defmodule Update do
    @moduledoc "Changes a queue entry on the server."
    @behaviour Alloy.Tool

    @impl true
    def name, do: "update_queue_entry"

    @impl true
    def concurrent?, do: false

    @impl true
    def description,
      do:
        "Changes a queued entry no loop has pulled: its `instructions`, `after` (the ids it " <>
          "waits on), `position` (lowest first) or `status` (queued or held). A pulled entry " <>
          "is refused, except `status` stopped given alone, which stops any open entry: one " <>
          "the queue still shows pulled that no loop is running."

    @impl true
    def input_schema,
      do: %{
        type: "object",
        properties: %{
          id: %{type: "string"},
          instructions: %{type: "string"},
          after: %{type: "array", items: %{type: "string"}},
          position: %{type: "integer"},
          status: %{type: "string", enum: ["queued", "held", "stopped"]}
        },
        required: ["id"]
      }

    @impl true
    def execute(%{"id" => "" <> _id} = input, _context) do
      args = Map.take(input, ~w(id instructions after position status))
      Workflow.QueueTools.ask("update_queue_entry", args)
    end

    def execute(_input, _context), do: {:error, "`id` names the entry to change."}
  end

  defmodule Delete do
    @moduledoc "Removes a queue entry on the server."
    @behaviour Alloy.Tool

    @impl true
    def name, do: "delete_queue_entry"

    @impl true
    def concurrent?, do: false

    @impl true
    def description,
      do:
        "Removes a queued entry no loop has pulled. The server refuses a pulled one: that " <>
          "is stopped (`update_queue_entry` with `status` stopped), never removed."

    @impl true
    def input_schema,
      do: %{type: "object", properties: %{id: %{type: "string"}}, required: ["id"]}

    @impl true
    def execute(%{"id" => "" <> id}, _context),
      do: Workflow.QueueTools.ask("delete_queue_entry", %{"id" => id})

    def execute(_input, _context), do: {:error, "`id` names the entry to remove."}
  end

  defmodule PullIn do
    @moduledoc "Pulls one thing on the project's line in, or sets it aside again."
    @behaviour Alloy.Tool

    @impl true
    def name, do: "pull_in"

    @impl true
    def concurrent?, do: false

    @impl true
    def description,
      do:
        "Pulls one thing on the project's line in, so it is handed out to be built though " <>
          "the line does not feed itself: `id` is a story's name, a journey's slug, an " <>
          "issue's id or a task's name. With `back` true it is set aside again, which the " <>
          "server refuses for one being worked."

    @impl true
    def input_schema,
      do: %{
        type: "object",
        properties: %{id: %{type: "string"}, back: %{type: "boolean"}},
        required: ["id"]
      }

    @impl true
    def execute(%{"id" => "" <> _id} = input, _context),
      do: Workflow.QueueTools.ask("pull_in", Map.take(input, ~w(id back)))

    def execute(_input, _context), do: {:error, "`id` names the thing to pull in."}
  end
end
