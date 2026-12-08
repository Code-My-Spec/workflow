defmodule Workflow.Works do
  @moduledoc """
  A work is a record on the server (`notes/works_contract.md`): made at hand-in,
  at the back of the project's queue, which the server keeps; pulled by a loop
  with a slot free (`Workflow.Run.next_in_slot/0`), updated by every report (`Workflow.Report`
  carries its `work_status`), and read back at the loop's first join, so a loop
  restart loses nothing. All on the line to the server (`Workflow.Server.call/3`).

  The record holds what the work is (`kind`, `id`, its `subject`) and where it
  is (`status`, `step`); how to run it here (repository, project, agents) is the
  loop's own, from its manager's settings. A loop with no line to a server makes
  no record and runs its hand-ins as before.
  """

  require Logger

  alias Workflow.Run

  # How a work is run here, and the loop's own bookkeeping: none of it is the
  # record's subject.
  @local ~w(kind id repo project agents agent root own turn queued review demo note)

  # No line to a server, or one that is not up (Slipstream's push refusals): the
  # hand-in runs here as before, not refused for want of a line.
  @down [:no_server, :not_joined, :not_connected]

  @doc """
  Has the server make the record of `work` as it is handed in, queued behind
  the project's others and waiting on its `"after"`: `:queued`, for a loop to
  pull. A held work handed in again claims the record it has: `{:ok, work}` to
  run, as the record says it. `:local` with no line to a server, or one not
  up; `{:error, why}` when it is refused, and nothing is run.
  """
  @spec hand_in(map()) :: :queued | {:ok, map()} | :local | {:error, term()}
  def hand_in(%{"kind" => kind, "id" => id} = work) do
    record = %{
      "kind" => kind,
      "id" => id,
      "workflow" => kind,
      "subject" => subject(work),
      "after" => List.wrap(work["after"])
    }

    case Workflow.Server.call("hand_in", record) do
      {:ok, %{"work" => %{"id" => ^id}}} -> :queued
      {:error, down} when down in @down -> :local
      other -> resumed(work, other)
    end
  end

  # Seen live: a journey held after three identical sends could not be handed in
  # again, because the server keeps its unfinished record. A work the loop is not
  # running resumes on the record it already holds; the refusal stands otherwise.
  defp resumed(%{"id" => id} = handed, refusal) do
    with false <- Enum.any?(Run.story_works(), &(&1["id"] == id)),
         {:ok, %{"work" => %{"id" => ^id} = record}} <-
           Workflow.Server.call("claim", %{"work" => id}) do
      {:ok, again(work(record), record, handed)}
    else
      _in_flight_or_not_ours -> refused(id, "hand_in", refusal)
    end
  end

  # A record at ci has landed and only waits for its verdict: handed in again,
  # it is a run of its own, with the words it is handed in with, from its first
  # step. Seen live (2026-12-07): a plan handed in again with the manager's
  # reason, while its last run waited on ci, was run as that record said it,
  # with the old words, back at ci.
  defp again(work, %{"step" => "ci"}, handed), do: anew(work, handed)

  # Seen live (2026-12-07): a replan the server handed out under the name of a
  # plan this loop had landed the day before ran as that finished work: every
  # step done with no commit, and the architect never asked. A record the
  # server holds open for a work that has landed here is a run of its own.
  defp again(work, _record, handed),
    do: if(landed_here?(work), do: anew(work, handed), else: work)

  defp anew(work, handed) do
    work
    |> Map.merge(Map.take(handed, ~w(text story title)))
    |> Map.delete("turn")
    |> Map.put("pulled", true)
  end

  defp landed_here?(%{"kind" => kind, "id" => id} = work),
    do: Workflow.Checkout.landed?(work["repo"] || here()["repo"], kind, id)

  @doc """
  Claims the server's `record` for this loop: `{:ok, work}`, the work to run as
  the claimed record says it, or `{:error, why}` when the server refuses.
  """
  @spec claim(map()) :: {:ok, map()} | {:error, term()}
  def claim(%{"id" => id}) do
    case Workflow.Server.call("claim", %{"work" => id}) do
      {:ok, %{"work" => %{"id" => ^id} = record}} -> {:ok, work(record)}
      other -> refused(id, "claim", other)
    end
  end

  @doc "A record the server made and pushed (`\"work\"`): claimed, then run."
  @spec taken(map()) :: :ok
  def taken(%{"id" => id} = record) do
    in_flight = Enum.any?(Run.story_works(), &(&1["id"] == id))

    with {:ok, work} <- claim(record) do
      # Made by the server for a work that landed here before: a run of its own.
      run(if(not in_flight and landed_here?(work), do: anew(work, %{}), else: work))
    end

    :ok
  end

  @doc """
  Direct execution, beside the queue (John, 2026-12-05: "you should have
  queuing and direct execution on workflow"): a record the server pushed as
  `"run"` is claimed and started at once. It was never queued, waits for no
  slot and holds none (`Workflow.Run.running/1`), since it changes no code.
  One this loop already runs is left alone: the server may send it twice.
  """
  @spec direct(map()) :: :ok
  def direct(%{"id" => id} = record) do
    with false <- Enum.any?(Run.story_works(), &(&1["id"] == id)),
         {:ok, work} <- claim(record) do
      Run.start_claimed(Map.put(work, "direct", true))
    end

    :ok
  end

  @doc """
  Every work this loop has claimed and the server still holds open, run on from
  the step its record shows; one the loop already keeps (in flight or queued)
  is left to it. Asked once, at the line's first join.

  Those of them stopped for good here, each by its kind, are named back to the
  server as `"stopped"`, which stops their records, and are not run. Seen live:
  some 114 works stopped here on 2026-12-05 stayed running on the server and
  were given a copy again at each restart.
  """
  @spec recover() :: :ok
  def recover do
    case Workflow.Server.call("claimed", %{}) do
      {:ok, %{"works" => records}} when is_list(records) ->
        kept = MapSet.new(Run.story_works(), & &1["id"])
        repo = here()["repo"]

        {stopped, open} =
          records
          |> Enum.filter(&match?(%{"id" => "" <> _, "status" => _}, &1))
          |> Enum.split_with(&Workflow.Checkout.cancelled?(repo, &1["id"], &1["kind"]))

        if stopped != [],
          do: Workflow.Server.call("claimed", %{"stopped" => Enum.map(stopped, & &1["id"])})

        for %{"id" => id, "status" => status} = record <- open,
            status in ["queued", "running"],
            id not in kept do
          Logger.info("[Workflow #{id}] recovered from its record at #{record["step"] || status}")
          run(recovered(record))
        end

      other ->
        Logger.warning("[Workflow.Works] claimed works not read: #{inspect(other)}")
    end

    :ok
  end

  # A direct work's record says so by its kind's own key, on a server that sends it.
  defp recovered(%{"direct" => true} = record), do: record |> work() |> Map.put("direct", true)
  defp recovered(record), do: work(record)

  # A work queued behind another is queued again; any other is started while
  # the machine has a slot, else waits for one. Seen live: a restart started all
  # 21 claimed works at once against a cap of 5, and the machine ground to a halt.
  defp run(%{"behind" => "" <> _} = work), do: Run.queue(work)
  defp run(%{"direct" => true} = work), do: Run.start_claimed(work)
  defp run(work), do: if(Run.slot?(), do: Run.start_claimed(work), else: Run.wait_for_slot(work))

  @doc """
  The work a record says, run here with the manager's repository, project and
  agents, and the agent's turn on the step the record shows given back. An
  entry made on the server's queue with no hand-in has no subject: it is read
  from its `"content"`, its domain object's file, with its `"instructions"`.
  """
  @spec work(map()) :: map()
  # The repository wins: a story or journey is read from its file in the main
  # copy here, whatever the record carries. Seen live: the server's copy of main
  # is a webhook behind, so a story pulled after its specification landed came
  # with the draft, which was written over the specified file (2026-12-05); and
  # a journey pulled a second after its interview pushed it came with no content.
  # A hand-in's own subject (its stages, rules or criteria) is kept as handed in.
  def work(%{"kind" => kind} = record) when kind in ["story", "journey"] do
    here = here()

    with true <- bare?(record),
         "" <> repo <- here["repo"],
         path = Workflow.StoryFile.located(Map.merge(record, here), repo),
         {:ok, content} <- File.read(Path.join(repo, path)) do
      read(record, content)
    else
      _unread -> served(record)
    end
  end

  def work(record), do: served(record)

  # What the server sent: its copy of the file, where the main copy has none.
  defp served(%{"content" => "" <> content} = record) do
    if bare?(record), do: read(record, content), else: plain(record)
  end

  defp served(record), do: plain(record)

  # A subject that says nothing to build from: none, or only a title. Seen live
  # (2026-12-07): a journey the line fed came with `%{"text" => title}`, its file
  # was never read, and its specify step stopped it for having no stages.
  defp bare?(record),
    do: (record["subject"] || %{}) |> Map.take(~w(stages rules criteria story)) == %{}

  # shortcut: read as the file says, with none of a hand-in's checks (ids,
  # open questions); run it through the manager's hand-in when that bites.
  defp read(record, content) do
    read = Workflow.StoryFile.read(content)

    read
    |> Map.put("criteria", Workflow.StoryFile.criteria(read))
    |> Map.merge(Map.take(record, ["instructions"]))
    |> then(&plain(Map.merge(record, %{"subject" => &1, "content" => nil})))
  end

  defp here do
    (Workflow.Manager.configured() || %{})
    |> Map.take(["repo", "project", "agents"])
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp plain(%{"kind" => kind, "id" => id} = record) do
    here = here()

    work = (record["subject"] || %{}) |> Map.drop(@local) |> Map.merge(here)
    work = Map.merge(work, %{"kind" => kind, "id" => id})

    case record["step"] do
      "" <> step -> Map.put(work, "turn", %{"step" => step, "note" => record["note"]})
      _none -> work
    end
  end

  defp subject(work), do: Map.drop(work, @local)

  defp refused(id, event, answer) do
    Logger.warning("[Workflow #{id}] #{event} refused by the server: #{inspect(answer)}")

    case answer do
      {:error, why} -> {:error, why}
      other -> {:error, other}
    end
  end
end
