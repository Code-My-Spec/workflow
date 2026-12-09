defmodule Workflow.Run do
  @moduledoc """
  Takes a piece of work as far as it will go in a checkout: the system's steps
  are run, an agent's step is handed to the agent the template names for it, on
  the provider the caller named, and the work is run again each time one ends.

  A work is `%{"kind" => "issue", "id" => _, "root" => _}`, with the `"text"` of
  what to do, a `"project"` when it is in a directory of the checkout, the
  `"agent"` every agent runs on and `"agents"` for one kind by its step's actor
  (each a `"provider"`, with a `"model"` and a `"key"` where it wants them), and
  a `"review"` ("pass" or "fail" with a `"note"`) or a `"demo"` ("approve" or "reject"
  with a `"note"`) when one is made by hand.
  """

  require Logger

  alias Workflow.Agents
  alias Workflow.Checkout
  alias Workflow.Project
  require Workflow.Project

  @templates %{
    "issue" => {Workflow.Steps, "issue"},
    "task" => {Workflow.Steps, "task"},
    "triage" => {Workflow.Steps, "triage"},
    "groom" => {Workflow.Steps, "groom"},
    "plan" => {Workflow.Steps, "plan"},
    "survey" => {Workflow.Steps, "survey"},
    "story" => Workflow.Story,
    "journey" => Workflow.Journey,
    "interview" => Workflow.Interview,
    "specify" => {Workflow.Interview, "specify"},
    "personas" => {Workflow.Interview, "personas"},
    "design-system" => {Workflow.Interview, "design-system"},
    "page-design" => {Workflow.Interview, "page-design"}
  }

  @doc "The kinds of work there is a template for."
  @spec kinds() :: [String.t()]
  def kinds, do: Enum.uniq(Map.keys(@templates) ++ Workflow.Workflows.names())

  @doc """
  The template a kind of work runs by: the loop's own module, or, for a kind
  only a workflow file names, that file's steps, each found by its name in
  `Workflow.Story`. Nil for a kind with neither.
  """
  @spec template(String.t()) :: Workflow.Template.t() | nil
  def template(kind) do
    cond do
      is_map_key(@templates, kind) -> Map.fetch!(@templates, kind)
      kind in Workflow.Workflows.names() -> {Workflow.Story, kind}
      true -> nil
    end
  end

  # A review, or an owner's decision on a demo, made by hand: the work key it
  # comes in under, the step it is recorded as, and its two answers.
  @decisions [
    {"review", "review", "pass", "fail"},
    {"demo", "approve", "approve", "reject"}
  ]

  # How many send-backs in a row that changed nothing a work takes before it waits
  # on its owner: a later step failing it, or its agent left on the same step, at a
  # tree an earlier send-back was already at. Seen live: QA sent back to the same
  # step five times in forty seconds; a coder flipping between two trees (promote
  # refused, revert, review failed, restore) six times in two minutes; review
  # failing three works eight times each at an unchanged branch. A send-back at a
  # tree none was at before resets the streak, so a progressing work (a retry on a
  # criterion's failing test, a failed review answered, a red gate fixed) is never
  # parked for it. Moving on to the next criterion is no send-back at all.
  @bounces 3

  @again "Your last turn ended with the work still on this step and nothing changed."

  # The note of the ci verdict a loop with no server gives itself.
  @no_server "no server, certify was the gate"

  @uncommitted "You left changes uncommitted. Commit them with git, then end your turn."

  @doc "The note an agent that left changes uncommitted is sent back with; the baseline eval counts it."
  @spec uncommitted_note() :: String.t()
  def uncommitted_note, do: @uncommitted

  @doc "How the manager is told a work ended: `<kind> <id>: <how>`; the baseline eval reads it back."
  @spec notice(String.t(), String.t(), String.t()) :: String.t()
  def notice(kind, id, how), do: "#{kind} #{id}: #{how}"

  @doc "Runs what the system can and answers the step the work is left on, nil when done."
  @spec step(map()) :: Workflow.step() | nil | :none
  def step(work) do
    # A work stopped for good is never run, cut a checkout again, or promoted.
    if cancelled?(work), do: :cancelled, else: with(%{} = work <- owned(work), do: checked(work))
  end

  @doc """
  Stops a work for good: it is marked so (see `Workflow.Checkout.cancel/2`), is
  no longer in flight, and its checkout and branch are taken away. An agent's
  turn running on it is ended first, and waited on, so no turn is left running
  in a checkout that is gone.
  """
  @spec cancel(map()) :: :ok
  def cancel(%{"repo" => repo, "kind" => kind, "id" => id} = work) do
    # One waiting on its owner is in flight nowhere, so unfly says nothing of it.
    # Seen live: works stopped while waiting stayed parked on the server.
    waited =
      with %{"reason" => "waiting on its owner" <> _, "step" => step} <-
             Checkout.stopped(repo, id),
           false <- File.exists?(Path.join(works_dir(), "#{id}.json")),
           do: step,
           else: (_ -> nil)

    Checkout.cancel(repo, id, kind)
    # One waiting for a slot never starts, and is reported stopped here: unfly
    # reports only a work in flight. Seen live: a restart re-took stopped works
    # the server still had running.
    if File.rm(Path.join(slot_dir(), "#{id}.json")) == :ok,
      do: Workflow.Report.queued(work, "stopped")

    end_turns(Checkout.root(repo, id))
    unfly(work, {"stopped", nil})
    if waited, do: Workflow.Report.ended(work, "stopped", waited)
    close_browser(id)
    Checkout.remove(repo, kind, id, work["project"])
  end

  # Why a paused work is stopped, and a task held for the manager to write.
  @paused "paused by the manager"
  @held "held for the manager to write"

  @doc """
  Pauses a work in flight: the turn running on it is ended and waited on, and
  the work is kept, stopped as paused at the step it was on, its checkout and
  its agents' conversations as they were. Its slot is freed. `{:ok, step}`, or
  `:none` for a work with no turn running. Nobody is told: the one who paused
  it knows.
  """
  @spec pause(map()) :: {:ok, String.t()} | :none
  def pause(%{"repo" => repo, "kind" => kind, "id" => id}) do
    root = Checkout.root(repo, id)

    with pid when is_pid(pid) <- :global.whereis_name({__MODULE__, :turns, root}),
         %{} = work <- Enum.find(read_works(works_dir()), &(&1["id"] == id)) do
      step = (look(%{"id" => id, "kind" => kind, "root" => root}) || %{})[:step] || "work"
      # Kept before the turn is ended, so the one watching it knows why it went down.
      Checkout.stop(root, id, step, @paused)
      end_turns(root)
      work = Map.put_new(work, "root", root)
      say(work, "paused at #{step}")
      unfly(work, {"stopped", step})
      close_browser(id)
      {:ok, step}
    else
      _no_turn -> :none
    end
  end

  # Paused by the manager, or held by the server (`hold/2`).
  defp paused?(%{"root" => root, "id" => id}) do
    match?(%{"reason" => @paused}, Checkout.stopped(root, id)) or
      is_binary(Checkout.held(root, id))
  end

  defp paused?(_work), do: false

  @doc """
  The server holds the work `id` (its `hold` event: a build whose story turned
  stub on main, issue 1231c2aa): whatever runs on it is ended, and it is kept
  at its step with its copy, out of flight, so nothing of it is promoted. The
  server can refuse an approval, but a build promotes here, on this machine, so
  the hold holds only if the loop obeys it. Its record is not told stopped: the
  server keeps it held. `unhold/1` carries it on.
  """
  @spec hold(String.t(), String.t() | nil) :: :ok | :none
  def hold(id, note) do
    with "" <> repo <- (Workflow.Manager.configured() || %{})["repo"] do
      Checkout.hold(repo, id, note)

      with %{} = work <- Enum.find(read_works(works_dir()), &(&1["id"] == id)),
           root = work["root"] || Checkout.root(repo, id),
           true <- File.dir?(root) do
        work = Map.put_new(work, "root", root)
        step = with %{step: %{name: name}} <- look(work), do: name, else: (_ -> "work")
        # Kept before what runs is ended, so the one watching it knows why it went down.
        Checkout.stop(root, id, step, Checkout.held(repo, id))
        end_turns(root)
        Logger.warning("[Workflow #{id}] #{Checkout.held(repo, id)}, at #{step}")
        say(work, "#{Checkout.held(repo, id)}, at #{step}")
        # No report: one of a stopped work would end the server's hold as stopped.
        unfly(work, nil)
        close_browser(id)
      end

      :ok
    else
      _no_repo -> :none
    end
  end

  @doc "The server's hold on the work `id` is lifted: it carries on from the step it was held at."
  @spec unhold(String.t()) :: :ok | :none
  def unhold(id) do
    with "" <> repo <- (Workflow.Manager.configured() || %{})["repo"],
         "" <> _held <- Checkout.held(repo, id) do
      Checkout.release(repo, id)
      root = Checkout.root(repo, id)

      with true <- File.dir?(root),
           false <- Enum.any?(read_works(works_dir()), &(&1["id"] == id)),
           %{"kind" => _} = kept <- Checkout.kept(root, id) do
        Logger.info("[Workflow #{id}] released by the server")

        work =
          kept
          |> Map.merge(Map.take(Workflow.Manager.configured(), ["repo", "project", "agents"]))
          |> Map.reject(fn {_key, value} -> is_nil(value) end)

        if slot?(), do: start_claimed(work), else: wait_for_slot(work)
      end

      :ok
    else
      _not_held -> :none
    end
  end

  # A task the manager writes itself: its copy is made and no agent is put on
  # it. The manager commits there and resumes it, and it goes on to its checks
  # and its review as any work does.
  defp held(work, step) do
    Checkout.stop(work["root"], work["id"], step.name, @held)

    land(
      work,
      "its copy is made at #{work["root"]}, and it is #{@held} at #{step.name}. " <>
        "Write and commit there, then resume it",
      {"stopped", step.name}
    )
  end

  # The name of the kind's merge step that sends a refused merge back to an agent.
  defp merge_step(kind) do
    with template when not is_nil(template) <- template(kind),
         %{name: name} <-
           Enum.find(
             Workflow.Template.steps(template),
             &(&1[:kind] == "merge" and is_map_key(&1[:on] || %{}, "refused"))
           ) do
      name
    else
      _none -> nil
    end
  end

  # Read from the main copy where there is one: an owned checkout is gone once stopped.
  defp cancelled?(%{"id" => id} = work),
    do: Checkout.cancelled?(work["repo"] || work["root"], id, work["kind"])

  # A work that names a repository but no root of its own gets a worktree checkout
  # cut beside it, reusing one already made for the same id. A work with a root
  # of its own is never the loop's to take away, even if it also names a repo.
  defp owned(%{"root" => _} = work), do: work

  # A copy its project's copy-setup cannot make runnable stops the work, saying why,
  # kept in the repository's git directory since no copy is left.
  defp owned(%{"kind" => kind, "id" => id, "repo" => repo} = work) do
    case Checkout.own(repo, kind, id, work["project"], work["at"]) do
      {:error, reason} ->
        # Stopped for good while its copy was being made: the copy was taken from
        # under its setup, which is no fault of the setup. Seen live (2026-12-08):
        # the manager read it as one and filed an issue for it.
        if cancelled?(work) do
          Logger.info("[Workflow #{id}] copy-setup ended: the work was stopped for good")
        else
          Logger.warning("[Workflow #{id}] copy-setup stopped: #{reason}")
          Checkout.stop(repo, id, "copy-setup", "stopped: #{reason}")
        end

        %{name: "copy-setup", actor: :system, note: reason, stop: true}

      # A kept branch handed in again that does not merge main goes on in its
      # copy: its merge step is recorded refused, so its own agent is sent to
      # merge main in. A workflow with no such route stops, as before.
      {:conflict, reason} ->
        root = Checkout.root(repo, id)

        case merge_step(kind) do
          nil ->
            Logger.warning("[Workflow #{id}] merge-main stopped: #{reason}")
            Checkout.stop(repo, id, "merge-main", "stopped: #{reason}")
            %{name: "merge-main", actor: :system, note: reason, stop: true}

          step ->
            Logger.warning("[Workflow #{id}] merge-main conflicted: #{reason}")
            Checkout.record(root, id, step, %{"status" => "refused", "note" => reason})
            work |> Map.put("root", root) |> Map.put("own", true)
        end

      root ->
        work |> Map.put("root", root) |> Map.put("own", true)
    end
  end

  # Seen live: a work stopped mid-turn had its worktree removed under the turn,
  # which then crashed reading it. The turns at work in a checkout are named by it
  # (see `turns/2`): they are killed, and their going down waited on.
  defp end_turns(root) do
    with pid when is_pid(pid) <- :global.whereis_name({__MODULE__, :turns, root}) do
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      receive do: ({:DOWN, ^ref, :process, _pid, _reason} -> :ok)
    end
  end

  @doc "Ends the turns of every work in flight, each left in flight: for a project that stops."
  @spec end_all_turns() :: :ok
  def end_all_turns do
    for work <- read_works(works_dir()),
        root = work["root"] || (work["repo"] && Checkout.root(work["repo"], work["id"])),
        is_binary(root),
        do: end_turns(root)

    :ok
  end

  # Taken away, and its branch deleted, once a work the loop made the checkout for is done.
  defp disown(%{"own" => true, "repo" => repo, "kind" => kind, "id" => id} = work),
    do: Checkout.disown(repo, kind, id, work["project"])

  defp disown(_not_owned), do: :ok

  defp checked(work) do
    with %{} <- prepared(work), do: advanced(work)
  end

  # What was handed in is kept, and its decisions recorded, before anything is run.
  # No story or journey file is written: those are the product manager's, and a
  # work is built from the one in the repository (John, 2026-12-05).
  defp prepared(%{"id" => id, "root" => root} = work) do
    with %{} = snapshot <- Checkout.snapshot(root, id) do
      Checkout.keep(root, id, work)

      # The owner's decision is an event, recorded as one pushed or posted is.
      Enum.each(@decisions, fn {key, step, pass, fail} ->
        if decision = decision(work, key, pass, fail),
          do:
            if(step == "approve",
              do: record_event(root, id, step, decision),
              else: Checkout.record(root, id, step, decision)
            )
      end)

      # Kept apart from the tree, so a merge or failed check first cannot lose it.
      if work["demo"] == "reject", do: Checkout.reject(root, id, work["note"] || "")

      snapshot
    end
  end

  defp advanced(%{"kind" => kind} = work) do
    case advance(template(kind), work) do
      nil ->
        disown(work)
        nil

      other ->
        other
    end
  end

  # The system step a work is on at a clean tree, found with nothing run; nil when on none.
  defp system_step(%{"kind" => kind} = work) do
    template = template(kind)
    snapshot = snapshot(template, work)

    case Workflow.current(template, snapshot) do
      %{actor: :system} = step when not snapshot.dirty? -> step
      _other -> nil
    end
  end

  # The checkout's own facts, and whatever more the template reads.
  defp snapshot(template, %{"id" => id, "root" => root} = work) do
    snapshot = Checkout.snapshot(root, id)

    # Loaded first (`Workflow.Template.observe/3`): the first look at a story ran
    # its tests before anyone had been asked to write one.
    Map.merge(snapshot, Workflow.Template.observe(template, work, snapshot))
  end

  @doc "Where the work is, with nothing run: its step and what was found at its tree."
  @spec look(map()) :: map() | :none
  def look(%{"kind" => kind, "id" => id, "root" => root} = work) do
    with %{} <- Checkout.snapshot(root, id) do
      template = template(kind)
      # The checkout's query alone has no criteria or stages: what was kept
      # beside its results fills those in, as they were handed in.
      work = Checkout.kept(root, id) |> Map.merge(work)
      snapshot = snapshot(template, work)
      step = Workflow.current(template, snapshot)

      %{
        id: id,
        kind: kind,
        done: is_nil(step),
        step: step && step.name,
        actor: step && step.actor,
        note: if(step, do: step.note, else: ci_note(snapshot)),
        head: snapshot.head,
        commits: snapshot.commits,
        found: Map.get(snapshot.results, snapshot.head, %{}),
        steps: steps(template, step),
        working: working?(root),
        log: Checkout.log(root),
        conversation: Workflow.Conversation.path(root, id)
      }
      |> stopped(root, id)
    end
  end

  # Why the loop gave up on the work, said only when it has.
  defp stopped(seen, root, id) do
    case Checkout.stopped(root, id) do
      nil -> seen
      stopped -> Map.put(seen, :stopped, stopped)
    end
  end

  # Whether a process is at work on the checkout now: its lock is held.
  defp working?(root) do
    lock = {{__MODULE__, root}, self()}

    case :global.set_lock(lock, [node()], 0) do
      true -> not :global.del_lock(lock, [node()])
      false -> true
    end
  end

  # Before the current step is done, the current step is current, the rest are waiting.
  defp steps(template, current) do
    index =
      current && Enum.find_index(Workflow.Template.steps(template), &(&1.name == current.name))

    template
    |> Workflow.Template.steps()
    |> Enum.with_index()
    |> Enum.map(fn {step, i} ->
      state =
        cond do
          is_nil(index) or i < index -> "done"
          i == index -> "current"
          true -> "waiting"
        end

      step |> Map.take([:name, :actor]) |> Map.put(:state, state)
    end)
  end

  defp decision(work, key, pass, fail) do
    case work[key] do
      ^pass -> %{"status" => pass}
      ^fail -> %{"status" => fail, "note" => work["note"]}
      _not_decided -> nil
    end
  end

  # A system step runs only on a clean tree, and the work is read again after it.
  defp advance(template, %{"id" => id, "root" => root} = work) do
    snapshot = snapshot(template, work)

    case Workflow.current(template, snapshot) do
      %{actor: :system, name: name} when not snapshot.dirty? ->
        Logger.info("[Workflow #{id}] #{name}")
        say(work, "#{name} started")
        report(work)
        result = Workflow.Template.perform(template, name, work, snapshot)
        Checkout.record(root, id, name, result)
        say(work, "#{name}: #{result["status"]}")
        advance(template, work)

      step ->
        step
    end
  end

  @doc """
  Records the event `name`, with its `payload`, for the work `id`, at its tree
  as any step's result is, and runs the work on from there in the background:
  an external step (`actor: :external`) is done once its event is recorded. The
  one way in for an event pushed on the server's channel or POSTed to
  `/works/:id/events`. Answers `:ok`, or `:none` with no copy for `id`.
  """
  @spec event(String.t(), String.t(), term()) :: :ok | :none
  def event(id, "hold", %{"status" => "held"} = payload), do: hold(id, payload["note"])
  def event(id, "hold", %{"status" => "released"}), do: unhold(id)

  def event(id, name, payload) do
    case waiting(id) do
      nil ->
        :none

      work ->
        payload = if is_map(payload), do: payload, else: %{}
        event(work, name, payload, red_main(work, name, payload))
    end
  end

  # Red as main is, which another work owns fixing: it waits, parked at ci, with
  # nothing recorded, so neither a restart nor a later run sends it back.
  defp event(work, "ci", _payload, {:waits, owner}) do
    say(work, "ci red, as main is: #{owner} is fixing main, and this waits for it to go green")
    report(work)
    :ok
  end

  defp event(%{"id" => id} = work, name, payload, _not_waiting) do
    record_event(work["root"], id, name, payload)
    # A round's answers are the round's, whatever tree they came in at.
    if name == "answers", do: Workflow.Interview.answered(work["root"], id, payload)
    # Before the owner runs on, so its ending never hands a green main over.
    if name == "ci" and payload["verdict"] != "red", do: main_green(id, payload)

    # A parked work resumes into a free slot, else as soon as one frees:
    # the loop's own call, with nothing waited on from the server (John,
    # 2026-11-29; works held for a server's resume sat for a day).
    if work["parked"] && not slot?(),
      do: wait_for_slot(Map.put(work, "event", name)),
      else: Project.task(fn -> watched(name, work) end)

    :ok
  end

  # See `Workflow.RedMain`: a red ci is main's or the work's own.
  defp red_main(%{"id" => id}, "ci", %{"verdict" => "red"} = payload),
    do: Workflow.RedMain.red(id, payload)

  defp red_main(_work, _name, _payload), do: nil

  # The owner's ci went green: main is, at a commit holding each waiting work's own.
  defp main_green(id, payload) do
    for waiting <- Workflow.RedMain.green(id) do
      event(waiting, "ci", %{
        "verdict" => "green",
        "commit" => payload["commit"],
        "note" =>
          "main went green at #{payload["commit"] || "its next commit"}: #{id} fixed what made it red"
      })
    end
  end

  # The owner of a red main ended without it going green: the first waiting takes it
  # over, run on from its red ci; one gone meanwhile passes it on.
  defp red_main_ended(id) do
    with {next, payload} <- Workflow.RedMain.ended(id),
         :none <- event(next, "ci", payload),
         do: red_main_ended(next)
  end

  defp record_event(root, id, name, payload),
    do: Checkout.record(root, id, name, Map.put(payload, "event", name))

  # A work waiting holds only its record: it is read back from its copy, in
  # flight or cut from the manager's repo, with the manager's agents.
  defp waiting(id) do
    manager = Workflow.Manager.configured() || %{}

    flying =
      with {:ok, json} <- File.read(Path.join(works_dir(), "#{id}.json")),
           {:ok, %{} = work} <- Jason.decode(json) do
        work
      else
        _none -> %{}
      end

    # In flight it is whole; else it was the manager's, cut beside the manager's repo.
    flying =
      if flying == %{} and manager["repo"],
        do: Map.take(manager, ["repo", "project", "agents"]),
        else: flying

    with nil <- Checkout.refused(id),
         "" <> root <- flying["root"] || (flying["repo"] && Checkout.root(flying["repo"], id)),
         true <- File.dir?(root) do
      flying
      |> Map.merge(Map.drop(Checkout.kept(root, id), ["review", "demo", "note"]))
      |> Map.merge(%{"id" => id, "root" => root})
    else
      _none -> nil
    end
  end

  @doc """
  Runs the work, and when it is left on an agent's step with an agent named for
  it, hands it over in the background. Answers the step and what became of it.
  """
  @spec start(map()) :: {Workflow.step() | nil | :none, String.t() | nil}
  def start(work), do: start(work, &background/1)

  defp background(fun), do: Project.task(fn -> fun.() end)

  # `run` runs the watched process: in the background, or where the caller waits on it.
  defp start(work, run) do
    if cancelled?(work), do: {:cancelled, nil}, else: start!(work, run)
  end

  # A copy not made yet is made, and its copy-setup run, as the work's first step,
  # in the watched process, never the caller's. Seen live: a 2m10s copy-setup ran
  # inside the manager's hand_in, Alloy's 120s tool timeout killed it, and the work
  # was left a worktree with no works file, never run and never reported. It is
  # kept as in flight before the copy is begun, so one cut short is resumed.
  defp start!(%{"repo" => repo, "id" => id} = work, run) when not is_map_key(work, "root") do
    # A copy whose copy-setup never passed is half-made: it is made again, here too.
    if File.dir?(Checkout.root(repo, id)) and not Checkout.copying?(repo, id) do
      copied(work, run)
    else
      fly(work)
      run.(fn -> copied(work, &apply(&1, [])) end)
      {%{name: "copy-setup", actor: :system, note: "making the work's copy"}, "started"}
    end
  end

  # A copy cut just now has not landed; one already made, resumed or handed in
  # again, may have (see `merged/1`).
  defp start!(work, run), do: owned!(work, run, merged(work))

  # Resolved once, so an agent's step and the turns after it run in the same checkout.
  # A copy-setup that fails is landed and said as any step's stop is; nothing is left
  # in flight that nobody runs.
  defp copied(work, run) do
    case owned(work) do
      %{stop: true, name: name, note: note} = step ->
        if cancelled?(work) do
          land(work)
          {:cancelled, nil}
        else
          land(work, "stopped at #{name}: stopped: #{note}", {"stopped", name})
          {step, "stopped: #{note}"}
        end

      owned ->
        Checkout.latch(owned["root"], owned)

        case owned!(anew(owned), run, nil) do
          {_step, "started"} = started ->
            started

          # Left with nobody to run it, as a hand-in made before the copy was: not in flight.
          left ->
            land(work)
            left
        end
    end
  end

  # A work the server handed out from its queue is a run of its own: what an
  # earlier run of the same id left at this tree is not its (`Checkout.anew/2`).
  # One read back after a restart (`Workflow.Works.recover/0`) keeps it all.
  defp anew(%{"pulled" => true, "root" => root, "id" => id} = work) do
    Checkout.anew(root, id)
    Map.delete(work, "pulled")
  end

  defp anew(work), do: work

  defp owned!(work, run, landed) do
    # Whose turn it was when the service went down, kept in flight by `turn/5`.
    {turn, work} = Map.pop(work, "turn")
    # Handed in again: what the checks found at this tree before is not reused.
    # A landed work's are kept: they are what it landed on.
    if is_nil(landed), do: Checkout.afresh(work["root"], work["id"])

    # A system step is run in the watched process, not the caller's: a caller
    # killed or timed out mid-step took `just` down with it, and nothing was said.
    with %{} <- prepared(work),
         _said <- say(work, "handed in"),
         :ok <- report(work),
         nil <- landed,
         # Handed in again with a branch whose work other works landed: done.
         nil <- on_main(work, Checkout.snapshot(work["root"], work["id"])),
         nil <- kept_turn(turn, work),
         %{} = step <- system_step(work) do
      run.(fn -> watch(step, work) end)
      {step, "started"}
    else
      :none ->
        {:none, nil}

      %{main: _, by: _} = found ->
        already_landed(work, found)
        {nil, nil}

      nil ->
        started(advanced(work), work)

      %{agent: _} = turn ->
        started(turn, work)

      {:landed, step} ->
        at_ci(step, work)
    end
  end

  # Seen live: two works landed and waiting on ci were restarted; `afresh` above
  # forgot certify at the tree they landed at, so certify ran again, merged main
  # in, and left them at a tree with no results, back on fix. A work whose
  # commits are all merged into the main copy (`Workflow.Checkout.landed?/3`) is
  # at its ci step, and only its ci event, recorded or not, says where it goes.
  # Asked of the repository it was cut from, as the manager asks it.
  # Seen live: two works parked at ci were not found landed there on a restart
  # with no server, so certify and review ran again before ci was skipped. One
  # whose results at its tree put it at ci was promoted there: it landed too.
  defp merged(%{"kind" => kind, "id" => id, "root" => root} = work) do
    with %{commits: 0, dirty?: false} = snapshot <- Checkout.snapshot(root, id),
         true <- at_ci?(kind, work) or Checkout.landed?(work["repo"], kind, id),
         # A kind with no ci to answer to (an interview) walks on as it is.
         %{} = coder <- repairer(Workflow.Template.steps(template(kind))) do
      case Workflow.Parts.ci(snapshot, coder.name) do
        :done -> {:landed, nil}
        {:to, _back, %{note: note}} -> {:landed, agent_step(coder, note) |> Map.put(:back, true)}
        %{note: note} -> {:landed, Map.put(Workflow.Parts.ci_step(), :note, note)}
      end
    else
      _not_landed -> nil
    end
  end

  defp merged(_no_root), do: nil

  # Who a red ci goes back to: the kind's coder, else the step its ci names.
  # Seen live (2026-12-05): a plan has no coder, so one that had landed and
  # waited on ci was not found landed at a restart, and the architect was asked
  # to plan it again.
  @doc false
  @spec repairer([Workflow.step()]) :: Workflow.step() | nil
  def repairer(steps) do
    Enum.find(steps, &(&1.actor == :coder)) ||
      with %{on: %{"red" => back}} <- Enum.find(steps, &(&1.name == "ci")),
           do: Enum.find(steps, &(&1.name == back))
  end

  defp at_ci?(kind, work) do
    template = template(kind)
    match?(%{name: "ci", actor: :external}, Workflow.current(template, snapshot(template, work)))
  end

  # Done on its ci verdict; waiting on its ci event, kept in flight as `left/2`
  # keeps it so the event finds it; or back to its coder on a red verdict.
  defp at_ci(nil, work) do
    disown(work)
    left(work, nil)
    {nil, nil}
  end

  defp at_ci(%{actor: :external} = step, work) do
    fly(work)
    left(work, step)
    {step, "waiting"}
  end

  defp at_ci(step, work), do: started(step, work)

  # Seen live: a service stopped while the coder answered a failed review came
  # back on certify, and stopped there dirty. A start runs certify afresh at the
  # tree, and certify comes before the review that failed there, so the work read
  # as on certify, and nothing kept said whose turn it was. The agent whose turn
  # it was is given it back, with the note it was given.
  defp kept_turn(%{"step" => name} = turn, %{"kind" => kind}) do
    if step =
         Enum.find(
           Workflow.Template.steps(template(kind)),
           &(&1.name == name and is_map_key(&1, :agent))
         ),
       do: agent_step(step, turn["note"])
  end

  defp kept_turn(_none, _work), do: nil

  defp agent_step(definition, note),
    do: definition |> Map.take([:name, :actor, :agent]) |> Map.put(:note, note)

  # A system step is left only by a dirty tree. With no agent at work in the
  # checkout nobody would commit it and the work would sit: it goes to its coder,
  # told what git says is uncommitted, as an agent that left changes is told to
  # commit them (see `uncommitted/3`). One with no coder to run is stopped.
  # Seen live: a service restarted under an agent mid-edit stranded the work.
  defp to_coder(%{actor: :system} = step, %{"kind" => kind, "root" => root} = work)
       when not is_map_key(step, :stop) do
    coder = Enum.find(Workflow.Template.steps(template(kind)), &(&1.actor == :coder))

    if coder && match?({:ok, _provider}, Agents.provider(coder, work)),
      do:
        agent_step(
          coder,
          "These changes in #{root} are uncommitted, and no agent is at work on them. " <>
            "`git status --short` says:\n\n#{Checkout.status(root)}\n" <>
            "Finish them or drop them, commit with git, then end your turn."
        ),
      else: step
  end

  defp to_coder(step, _work), do: step

  defp started(step, work) do
    case to_coder(step, work) do
      # A step the template says nobody can act on: the work is stopped, saying why.
      %{stop: true, note: note} = step ->
        stop(work, step, "stopped: #{note}")
        {step, "stopped: #{note}"}

      %{agent: _} = step when is_map_key(work, "hold") ->
        held(work, step)
        {step, "started"}

      %{agent: _} = step ->
        case Agents.provider(step, work) do
          {:ok, _provider} ->
            Project.task(fn -> watch(step, work) end)
            {step, "started"}

          :none ->
            {step, nil}

          # An agent named that cannot run would leave the work sitting: it is stopped.
          {:error, reason} ->
            stop(work, step, "not started: #{reason}")
            {step, "not started: #{reason}"}
        end

      # A dirty tree with no coder to give it to (see `to_coder/2`): it is stopped.
      # Seen live: a service restarted under an agent mid-edit dropped the work.
      %{actor: :system} = step ->
        reason = dirty(work["root"])
        lock = {{__MODULE__, work["root"]}, self()}

        case :global.trans(lock, fn -> stop(work, step, reason) end, [node()], 0) do
          :aborted -> {step, nil}
          _stopped -> {step, reason}
        end

      other ->
        {other, nil}
    end
  end

  # The turns run in a process of their own, monitored: one that goes down is
  # stopped, never lost. Its lock on the checkout goes with it, since
  # `:global.trans` releases a lock when its holder dies.
  defp watch(step, work, event? \\ false) do
    {_pid, ref} = spawn_monitor(Project.bound(fn -> turns(step, work, event?) end))

    receive do
      {:DOWN, ^ref, :process, _pid, :normal} ->
        :ok

      {:DOWN, ^ref, :process, _pid, reason} ->
        # Paused (see `pause/1`): it is kept as it is, and nobody is told.
        if paused?(work),
          do: :ok,
          else: stop(work, step, "its turns went down: #{Exception.format_exit(reason)}")
    end
  end

  # The work run on from an event recorded for it (see `event/3`).
  defp watched(name, work), do: watch(%{name: name, actor: :system, note: nil}, work, true)

  defp turns(step, %{"root" => root} = work, event?) do
    # One agent at a time in a checkout; a second call while it works starts none.
    # The lock is the checkout; the id's second part is who asks for it. The work
    # is kept as in flight only once the lock is held, so one that starts none
    # leaves nothing behind for a restart.
    case :global.trans(
           {{__MODULE__, root}, self()},
           fn ->
             # Named by the checkout, so a stop can end it (see `end_turns/1`).
             :global.re_register_name({__MODULE__, :turns, root}, self())
             fly(work)

             if step.actor == :system,
               do: system(work),
               else: turn(step, work)
           end,
           [node()],
           0
         ) do
      # Seen live: promote pushed, the server's ci event came while the work's own
      # turn still held the checkout, and was dropped. The event is recorded, but
      # a holder that read the tree before it came parks the work at ci for good.
      # An event waits for the holder, then runs the work on, unless the work
      # ended meanwhile: the holder took the event, or it was stopped.
      :aborted when event? ->
        Logger.info("[Workflow #{work["id"]}] #{step.name} waits: an agent is at work in #{root}")
        held(root)

        if waiting(work["id"]) && not cancelled?(work),
          do: turns(step, work, true),
          else: Logger.info("[Workflow #{work["id"]}] #{step.name}: the work ended meanwhile")

      :aborted ->
        Logger.info(
          "[Workflow #{work["id"]}] #{step.name} not started: an agent is already at work in #{root}"
        )

      _ran ->
        :ok
    end
  end

  # Until the checkout's holder lets it go: its turns going down, when they are
  # named; else (a stop in `started/2`, or turns not named yet) its lock freeing.
  # The holder never waits on an event, so this cannot wait on itself.
  defp held(root) do
    case :global.whereis_name({__MODULE__, :turns, root}) do
      pid when is_pid(pid) ->
        ref = Process.monitor(pid)
        receive do: ({:DOWN, ^ref, :process, _pid, _reason} -> :ok)

      :undefined ->
        :global.trans({{__MODULE__, root}, self()}, fn -> :ok end, [node()], :infinity)
    end
  end

  # The system's steps, run under the checkout's lock with the work in flight,
  # and what they leave it on taken as `start/1` would have.
  defp system(%{"root" => root} = work) do
    case to_coder(step(work), work) do
      %{stop: true, note: note} = step ->
        stop(work, step, "stopped: #{note}")

      %{agent: _} = step when is_map_key(work, "hold") ->
        held(work, step)

      %{agent: _} = step ->
        case Agents.provider(step, work) do
          {:ok, _provider} -> turn(step, work)
          :none -> land(work, landed(step))
          {:error, reason} -> stop(work, step, "not started: #{reason}")
        end

      %{actor: :system} = step ->
        stop(work, step, dirty(root))

      left ->
        left(work, left)
    end
  end

  # What git says is uncommitted, not a guess at why: seen live, a tree dirty only
  # with untracked leftovers that main ignores was stopped as "uncommitted changes".
  defp dirty(root) do
    "stopped: uncommitted changes in #{root} and no agent at work on them. " <>
      "`git status --short` says:\n\n#{Checkout.status(root)}"
  end

  # Nothing the system does runs on a dirty tree, so work left uncommitted would
  # leave the work where it is: the agent that left it is told to commit it.
  # Seen live: QA force-added a scratch file under an ignored folder, the next
  # test run rewrote it, and the work stopped dirty. Such paths leave the branch.
  defp uncommitted(step, root, id) do
    if Checkout.snapshot(root, id).dirty? do
      note =
        case Checkout.ignored_changes(root) do
          [] ->
            @uncommitted

          paths ->
            "These changed paths are committed but named in .gitignore: " <>
              Enum.join(paths, ", ") <>
              ". Take them out of the branch with `git rm --cached <path>`, commit that " <>
              "with git, then end your turn."
        end

      if step.note != note, do: %{step | note: note}
    end
  end

  # How often the work was sent back is kept with it in flight, so a run an event
  # starts (a red ci) counts on; with the last agent's final words, for the stop note.
  # A work sent back whose branch is on main already is never sent: it is done.
  defp turn(step, %{"id" => id, "root" => root} = work) do
    snapshot = Checkout.snapshot(root, id)

    case step[:back] && on_main(work, snapshot) do
      %{} = found -> already_landed(work, found)
      _not -> turn!(step, work, snapshot)
    end
  end

  defp turn!(step, work, snapshot) do
    # The branch's commits before the agent's turn, to tell whether it made one.
    {from, tree} =
      case snapshot do
        %{commits: commits, head: head} -> {commits, head}
        _no_git -> {nil, nil}
      end

    work = bounced(work, step, tree)
    parked? = work["bounces"] >= @bounces

    unless parked?, do: say(work, "#{step.name} started (#{step.actor})")
    # Whose turn it is, kept in flight so a restart gives it back (see `kept_turn/2`).
    fly(Map.put(work, "turn", %{"step" => step.name, "note" => step.note}))
    report(work)

    case not parked? && agent_turn(step, work) do
      false ->
        wait(work, step, "sent back #{@bounces} times with nothing changed" <> told(work["said"]))

      {:error, error} ->
        stop(work, step, "parked: its run ended in error twice: #{inspect(error)}")

      decided ->
        turned(step, work, decided, from)
    end
  end

  # The streak of send-backs at a tree an earlier send-back was at (see `@bounces`).
  # Every such tree is kept, so a coder flipping between two counts on.
  defp bounced(work, %{back: true}, tree) do
    trees = work["sent_back_at"] || []
    streak = if tree in trees, do: (work["bounces"] || 0) + 1, else: 0
    work |> Map.put("bounces", streak) |> Map.put("sent_back_at", Enum.uniq([tree | trees]))
  end

  defp bounced(work, _step, _tree), do: Map.put_new(work, "bounces", 0)

  # Whether all the branch did is on the main it targets (`Workflow.Checkout.on_main/3`),
  # its story file aside. One that promoted landed itself: a red ci is its to fix.
  defp on_main(%{"root" => root} = work, %{main: main, results: results}) do
    promoted? =
      Enum.any?(Map.values(results), &match?(%{"promote" => %{"status" => "promoted"}}, &1))

    unless promoted?, do: Checkout.on_main(root, main, Workflow.StoryFile.paths(work))
  end

  defp on_main(_work, _no_git), do: nil

  # Closed as done, never sent back: other works landed what it was for. The
  # manager is told (`land/3`), naming what landed it.
  defp already_landed(%{"id" => id} = work, %{main: main, by: by}) do
    Logger.info("[Workflow #{id}] already on main #{main}, landed by #{by}")
    land(work, "done: already on main (#{main}), landed by #{by}", {"done", nil})
    disown(work)
    Agents.forget(id)
  end

  # A work stopped for good while its agent's turn ran: nothing more is done in it.
  defp turned(step, work, decided, from) do
    if cancelled?(work),
      do: land(work, landed(:cancelled)),
      else: turned!(step, work, decided, from)
  end

  defp turned!(step, %{"id" => id, "root" => root} = work, decided, from) do
    # Seen live: a coder's turn that changed nothing logged no reason at all.
    {words, decided} = Map.pop(decided, "said")
    work = if words, do: Map.put(work, "said", words), else: work
    # Seen live: the turn's record outlived the turn, so a work left with its owner
    # was reported on its agent's step and the server never offered the decision.
    fly(work)
    # What an agent decided is its step's result, at the tree it decided it at.
    if decided != %{}, do: Checkout.record(root, id, step.name, decided)
    # A turn on `work`, or an interview's own step, was given any rejection note
    # still owed: it is answered.
    if step.name in ["work", "interview", "design"], do: Checkout.answered(root, id)
    # Whose commit the tree is, and the commits before the turn that made it, for a
    # template that reads a result by who made it.
    Checkout.record(root, id, "by", %{"step" => step.name, "at" => Checkout.now(), "from" => from})

    said = Enum.reject([decided["status"], decided["note"] || words], &is_nil/1)
    say(work, "#{step.name} turn by the #{step.actor} ended: #{Enum.join(said, ": ")}")
    work = Map.drop(work, ["review", "demo", "note"])
    # The turn is over: none is kept in flight to be given back.
    fly(work)

    # Seen live: a reviewer's check run left untracked logs, and the work sat on
    # promote saying no reason. A dirty system step after a turn is taken as
    # `system/1` takes it: to the coder, else stopped saying what git says.
    case uncommitted(step, root, id) || to_coder(step(retried(work)), work) do
      # An agent's step again: an agent that moved nothing is told so, not left
      # sitting on it; `@bounces` bounds how often.
      %{agent: _} = next ->
        turn(again(next, step), work)

      %{actor: :system} = left ->
        stop(work, left, dirty(root))

      left ->
        left(work, left)
    end
  end

  # A check of the loop's own that failed at the tree the turn left is run there
  # once more before its agent is sent back again (`Workflow.Checkout.retry/3`):
  # an agent that changed nothing may have found nothing to change.
  defp retried(%{"id" => id, "root" => root} = work) do
    case Checkout.retry(root, id, ["run", "certify"]) do
      [] ->
        work

      steps ->
        Logger.info(
          "[Workflow #{id}] #{Enum.join(steps, ", ")} failed at this tree: run again once"
        )

        say(work, "#{Enum.join(steps, ", ")} failed at this tree and is run again once")
        work
    end
  end

  # landed, waiting on its owner or done.
  # An agent's conversation is not kept while the work waits on the world.
  # Parked: it holds no slot while it waits, so one waiting for a slot takes it.
  # With no server configured no ci event will ever come: certify was the gate, and
  # the work passes ci at once as skipped, as one sent a skipped ci event does.
  # Seen live: five works sat parked at ci forever on a loop with no server.
  defp left(%{"id" => id, "root" => root} = work, %{actor: :external, name: "ci"} = step) do
    if server?() do
      parked(work, step)
    else
      record_event(root, id, "ci", %{"verdict" => "skipped", "note" => @no_server})

      case step(work) do
        %{actor: :external} = still -> parked(work, still)
        next -> left(work, next)
      end
    end
  end

  defp left(work, %{actor: :external} = step), do: parked(work, step)

  defp left(%{"id" => id} = work, left) do
    # Read before the work ends, handed in after: its checkout goes as it lands.
    written = if is_nil(left), do: written(work), else: []
    land(work, landed(left), if(is_nil(left), do: {"done", nil}))
    # Seen live: pushed before the report, the server checked the pass against
    # the report before it and found no page named. The report goes first.
    if match?(%{actor: :owner}, left), do: Checkout.offer(work["root"], id)

    if written != [],
      do: Logger.info("[Workflow #{id}] queued: " <> Workflow.Interview.queue(work, written))

    if is_nil(left), do: Agents.forget(id)
    Logger.info("[Workflow #{id}] left on #{(is_map(left) && left.name) || "done"}")
  end

  defp parked(%{"id" => id} = work, %{name: name}) do
    fly(work, true)
    Agents.forget(id)
    say(work, "waiting on the event #{name}")
    next_in_slot()
  end

  # A server the loop dials, as `Workflow.Application` starts a line to one.
  defp server? do
    match?(
      %{"url" => "" <> _, "project_id" => "" <> _},
      Project.get(:server)
    )
  end

  # Giving up is kept with the work's results and said once, never left silent.
  defp stop(work, step, reason) do
    if cancelled?(work), do: land(work), else: stop!(work, step, reason)
  end

  defp stop!(%{"id" => id, "root" => root} = work, step, reason) do
    Logger.warning("[Workflow #{id}] #{step.name} #{reason}")
    Checkout.stop(root, id, step.name, reason)
    land(work, "stopped at #{step.name}: #{reason}", {"stopped", step.name})
  end

  # Kept where a stop is, so the manager's look says why, and said as a work
  # waiting on its owner says it.
  defp wait(%{"id" => id, "root" => root} = work, step, why) do
    reason = "waiting on its owner: #{why}"
    Logger.warning("[Workflow #{id}] #{step.name} #{reason}")
    Checkout.stop(root, id, step.name, reason)
    report(work)
    land(work, landed(%{step | note: why}))
  end

  # A change of step or status a recorded result does not send (a hand-in,
  # entering a step, a wait on the owner): the work's whole picture, to the
  # server. A stop and the end send the last report (`unfly/2`).
  defp report(%{"root" => root, "id" => id}), do: Workflow.Report.recorded(root, id)

  # An agent's last words, said in a stop note.
  defp told(nil), do: ""
  defp told(words), do: ". Its last turn ended saying: #{words}"

  defp landed(nil), do: "done"
  defp landed(:cancelled), do: "stopped for good by the manager"
  defp landed(%{name: name, note: note}), do: "waiting on its owner at #{name}: #{note}"
  defp landed(left), do: "left on #{inspect(left)}"

  @doc """
  Starts again every work that was in flight when the service went down. One
  whose agent can no longer be run, its key being kept nowhere, is stopped by
  `start/1` with that as its reason.
  """
  @spec resume() :: :ok
  def resume do
    works =
      for file <- Path.wildcard(Path.join(works_dir(), "*.json")),
          {:ok, json} <- [File.read(file)],
          {:ok, %{} = work} <- [Jason.decode(json)],
          known?(work),
          do: work

    # Seen live: works mid agent step waited, working: false, while resume went
    # one by one through every work whose name sorts before theirs. Those whose
    # agent was at work go first, each on its own, as many as the cap has slots
    # for; the rest wait for a slot, their turn kept, as a parked work does.
    {turns, rest} = Enum.split_with(works, &(is_map(&1["turn"]) and &1["parked"] != true))
    {now, later} = Enum.split(turns, slots_for(turns))

    for work <- later do
      File.rm(Path.join(works_dir(), "#{work["id"]}.json"))
      wait_for_slot(work)
    end

    for work <- now, do: Project.task(fn -> resumed_in_flight(work) end)
    for work <- rest, do: resumed_in_flight(work)

    # One queued behind a work no longer in flight or queued is started.
    ids = Enum.map(story_works(), & &1["id"])

    for %{"queued" => true, "behind" => behind} <- story_works(),
        behind not in ids,
        do: release(behind)

    next_in_slot()
  end

  # Seen live: a work of a kind since cut ("provision") crashed resume for
  # every work after it. One with no template is left alone, its file as it is.
  defp known?(work) do
    known = is_binary(work["kind"]) and template(work["kind"]) != nil

    unless known,
      do:
        Logger.warning(
          "[Workflow #{work["id"]}] not resumed: its kind #{inspect(work["kind"])} has no template"
        )

    known
  end

  # Done, the owner's, or not runnable: no longer in flight. One waiting on its
  # ci event stays, so the event finds it. One still in flight here is dropped
  # by the loop: it has ended, stopped.
  defp resumed_in_flight(work) do
    case start(work) do
      {_step, agent} when agent in ["started", "waiting"] -> :ok
      # Seen live: a work waiting on a round's answers was reported stopped by a
      # restart and left the server's queue. It stays, so its event finds it.
      {%{actor: :external}, _none} -> :ok
      _ended -> unfly(work, {"stopped", nil})
    end
  end

  # How many of the works whose agent was at work get it back now: the slots
  # free under the machine's cap, counting their own as free; all, with no manager.
  defp slots_for(turns) do
    case Workflow.Manager.configured() do
      nil ->
        length(turns)

      manager ->
        {flying, cap} = Workflow.Machine.in_flight(manager["cap"] || 3)
        max(cap - (flying - length(turns)), 0)
    end
  end

  @doc "Why the loop gave up on the work, or `nil` while it has not."
  @spec stopped(map()) :: map() | nil
  # Read from the repository where the loop owns the copy: it shares the copy's
  # git directory, and is there when a copy-setup that failed left no copy.
  def stopped(%{"id" => id} = work), do: Checkout.stopped(work["root"] || work["repo"], id)

  # A work in flight is kept on disk by its id, so a restart can resume it; a
  # key is kept nowhere, so it is taken out of what each agent runs on. One
  # `parked` (waiting on its ci event) is kept so, and holds no slot (`running/0`).
  defp fly(%{"id" => id} = work, parked \\ false) do
    keyless =
      work
      |> Map.delete("parked")
      |> then(&if(parked, do: Map.put(&1, "parked", true), else: &1))
      |> Map.replace_lazy("agent", &keyless/1)
      |> Map.replace_lazy(
        "agents",
        &Map.new(&1, fn {actor, agent} -> {actor, keyless(agent)} end)
      )

    File.mkdir_p!(works_dir())
    File.write!(Path.join(works_dir(), "#{id}.json"), Jason.encode!(keyless))
  end

  defp keyless(%{} = agent), do: Map.delete(agent, "key")
  defp keyless(agent), do: agent

  # The work's agent-browser session (see Agents.run) goes with it; a machine
  # without agent-browser has none to close.
  defp close_browser(id) do
    Application.get_env(:workflow, :cmd, &System.cmd/3).(
      "agent-browser",
      ["--session", id, "close"],
      stderr_to_stdout: true
    )
  rescue
    ErlangError -> :ok
  end

  # Done, waiting on its owner, or stopped: nothing left to resume. A work queued
  # behind it starts now.
  defp land(work), do: unfly(work, nil)

  # A work that ends (`ended` is its status and the step it ended at) sends its
  # last report before its file is removed (`Workflow.Report.ended/3`): once,
  # under a lock on its file and only while the file is there, so a second path
  # ending the same work (a stop after its ci event) sends none.
  defp unfly(%{"id" => id} = work, ended) do
    file = Path.join(works_dir(), "#{id}.json")

    :global.trans(
      {{__MODULE__, :ended, file}, self()},
      fn ->
        with {status, step} <- ended,
             true <- File.exists?(file),
             do: Workflow.Report.ended(work, status, step)

        File.rm(file)
      end,
      [node()]
    )

    release(id)
    red_main_ended(id)
    next_in_slot()
  end

  @doc """
  How many works hold a slot: those in flight, but those parked, waiting on
  their ci event, and those run directly (`Workflow.Works.direct/1`), which
  change no code. A work waiting on its owner is not in flight at all.
  """
  @spec running(String.t()) :: non_neg_integer()
  def running(dir \\ works_dir()),
    do: Enum.count(read_works(dir), &(&1["parked"] != true and &1["direct"] != true))

  @doc """
  Whether a slot is free on the machine, under the cap its projects share
  (`Workflow.Machine`, from the manager's `"cap"`, default 3); always, with no manager.
  """
  @spec slot?(pos_integer() | nil) :: boolean()
  def slot?(cap \\ nil) do
    case {cap, Workflow.Manager.configured()} do
      {nil, nil} ->
        true

      {cap, manager} ->
        {flying, cap} = Workflow.Machine.in_flight(cap || manager["cap"] || 3)
        flying < cap
    end
  end

  @doc """
  A parked work whose answer came with no slot free waits for one: kept under
  the works directory's `slot/`, and resumed, the first to wait first, as soon
  as a slot frees. Nothing running is interrupted. One with an `"event"` is run
  on from that event (see `event/3`); else it is started (see `start/1`).
  """
  @spec wait_for_slot(map()) :: :ok
  def wait_for_slot(%{"id" => id} = work) do
    File.mkdir_p!(slot_dir())
    since = System.os_time(:nanosecond)
    work = work |> keyless() |> Map.put("waiting_since", since)
    File.write!(Path.join(slot_dir(), "#{id}.json"), Jason.encode!(work))
    # Its record shows it queued, not the running it may have been before.
    Workflow.Report.queued(work)
    # A slot freed while it was being kept is not missed.
    next_in_slot()
  end

  defp slot_dir, do: Path.join(works_dir(), "slot")

  @doc """
  Fills a free slot, if there is one: a parked work waiting for a slot
  (`wait_for_slot/1`) goes first, since it is already under way; else the next
  work of the project's queue, which the server keeps, is pulled. Called
  whenever a slot may have freed, and now and then by the served loop, so an
  entry anyone adds to the queue is taken as soon as a slot is free.
  """
  @spec next_in_slot() :: :ok
  def next_in_slot do
    :global.trans(
      {{__MODULE__, :slot, works_dir()}, self()},
      fn ->
        case Enum.sort_by(read_works(slot_dir()), & &1["waiting_since"]) do
          # The cap it was kept at, where the manager that kept it named one.
          [first | _] -> slot?(first["cap"]) && resumed(first)
          [] -> next_queued()
        end
      end,
      [node()]
    )

    :ok
  end

  # The first work waiting for a slot takes the one free, with the manager's
  # agents, whose keys were kept nowhere.
  defp resumed(first) do
    with :ok <- File.rm(Path.join(slot_dir(), "#{first["id"]}.json")), do: go_on(first)
  end

  defp go_on(kept) do
    {event, work} = kept |> Map.drop(["waiting_since", "cap"]) |> Map.pop("event")
    work = with_agents(work)

    if event,
      do: Project.task(fn -> watched(event, work) end),
      else: Project.task(fn -> start(work) end)
  end

  defp with_agents(work) do
    agents = (Workflow.Manager.configured() || %{})["agents"]
    if agents, do: Map.put(work, "agents", agents), else: work
  end

  # The queue is the server's: with a slot free, the loop says what it has free
  # (`free/0`) and is given what to run, each already claimed. Each is kept in
  # flight before it is started, so its slot is taken at once. The loop keeps no
  # queue of its own (John, 2026-11-29). An older server answers one `"work"`, a
  # newer every work it hands out as `"works"`.
  defp next_queued do
    # Switched in memory (`pulls/0`); `Workflow.Server.call/3` caps what is sent.
    with false <- pulls() == :off,
         true <- slot?(),
         {:ok, reply} <- asked(Workflow.Server.call("pull", %{"free" => free()})) do
      for %{"id" => "" <> _} = record <- pulled(reply), do: run_pulled(record)
    end
  end

  # A pull that brings nothing left no line, so "the loop never asked" and "the
  # server gave nothing" read the same (seen live, 2026-12-07).
  defp asked({:ok, reply} = answer) do
    Logger.info("[Workflow] pull answered: #{length(pulled(reply))} works")
    answer
  end

  defp asked(answer) do
    Logger.info("[Workflow] pull not answered: #{inspect(answer)}")
    answer
  end

  defp pulled(%{"works" => records}) when is_list(records), do: records
  defp pulled(%{"work" => %{} = record}), do: [record]
  defp pulled(_none), do: []

  @doc """
  Starts a work this loop holds the server's claim on (pushed, recovered or run
  directly) as a pulled one is: kept in flight first, so however its start ends
  (it landed already, it was stopped for good, its start died) its record is
  told, never left running with nothing run.
  """
  @spec start_claimed(map()) :: :ok
  def start_claimed(work) do
    fly(work)
    start_pulled(work, 2)
    :ok
  end

  defp run_pulled(%{"id" => id} = record) do
    Logger.info("[Workflow #{id}] pulled from the queue")
    work = record |> Workflow.Works.work() |> Map.put("pulled", true)
    fly(work)

    Project.task(fn -> start_pulled(work, 2) end)
  end

  # Seen live (2026-12-07): a pulled work's start died, its file stayed, and
  # nothing ran it again: the reconnect recovery leaves a kept work alone, so it
  # sat "running" on the server for half an hour with no step. A start that
  # fails is tried once more, then the work is reported stopped, never left
  # silent.
  defp start_pulled(%{"id" => id} = work, tries) do
    # Not runnable after all (stopped for good here, or no repository): it
    # holds no slot, and its record is told so. Seen live: a claim the loop
    # would not run was held in silence, and its record stayed running.
    with {status, _agent} when status in [:none, :cancelled] <- start(work) do
      Workflow.Report.queued(work, "stopped")
      land(work)
    end
  catch
    kind, why ->
      Logger.warning(
        "[Workflow #{id}] not started after its pull (#{tries - 1} more tries): " <>
          Exception.format_banner(kind, why, __STACKTRACE__)
      )

      if tries > 1, do: start_pulled(work, tries - 1), else: unfly(work, {"stopped", nil})
  end

  @doc """
  Whether the calling process's project may pull, as switched in memory, never
  on disk: `:off`, `:open`, or the project's caps. Used 2026-12-07, when the
  server handed out work that was already done, to stop every pull and then
  open them again a project and a worker at a time.

    * `Application.put_env(:workflow, :pulls_off, true)`: every project off.
    * `Application.put_env(:workflow, :pulls, %{"top" => %{"build" => 1}})`:
      only the projects named may pull, each within its caps; one not named is
      off. A project is named as its folder under `projects/`, the one at the
      top as `"top"`. A worker with no cap is 0.
    * Neither set: every project pulls as usual.
  """
  @spec pulls() :: :off | :open | map()
  def pulls do
    caps = Application.get_env(:workflow, :pulls)

    cond do
      Application.get_env(:workflow, :pulls_off, false) -> :off
      is_map(caps) -> Map.get(caps, project_name(), :off)
      true -> :open
    end
  end

  defp project_name do
    case Project.current() do
      %{name: "" <> name} -> name
      _top -> "top"
    end
  end

  @doc """
  Sets one project's pull caps in the list, leaving every other project's as
  it is (`"top"` names the project at the top; `nil` for `caps` takes the
  project out, which is off). Seen live (2026-12-07): the whole list was
  written again twice, each time dropping a project someone else had added.
  Answers the list as it now stands.
  """
  @spec set_pulls(String.t(), map() | nil) :: map()
  def set_pulls(project, caps) when is_binary(project) do
    list = Application.get_env(:workflow, :pulls) || %{}
    list = if caps, do: Map.put(list, project, caps), else: Map.delete(list, project)
    Application.put_env(:workflow, :pulls, list)
    list
  end

  @doc """
  `free` as a pull may say it under `caps`: `"build"` is the cap less the works
  running in this project now, so a cap of 1 is one build at a time; any other
  worker is the lesser of what is free and its cap.
  """
  @spec capped(map(), map()) :: map()
  def capped(free, caps) do
    Map.new(free, fn
      {"build", n} -> {"build", n |> min((caps["build"] || 0) - running(works_dir())) |> max(0)}
      {worker, n} -> {worker, min(n, caps[worker] || 0)}
    end)
  end

  @doc """
  What this loop has free, told the server at each pull: `"build"`, the slots
  free under the machine's cap, where a parked work keeps its own (John,
  2026-12-06); and 1 each for `"product_manager"` and `"architect"` while no turn
  of theirs runs here, else 0.
  """
  @spec free() :: %{String.t() => non_neg_integer()}
  def free do
    cap = (Workflow.Manager.configured() || %{})["cap"] || 3
    {holding, cap} = Workflow.Machine.in_flight(cap, &holding/1)

    %{
      "build" => max(cap - holding, 0),
      "product_manager" => if(turning?(:product), do: 0, else: 1),
      "architect" => if(turning?(:architect), do: 0, else: 1)
    }
  end

  # Works holding a build slot: every one in flight but those run directly.
  defp holding(dir), do: Enum.count(read_works(dir), &(&1["direct"] != true))

  defp turning?(actor), do: Registry.lookup(Workflow.Turns, {works_dir(), actor}) != []

  @doc """
  Queues `work` behind the work its `"behind"` names: kept under the works
  directory's `queued/`, and started (see `start/1`) once that work is done or
  stopped, at once when it is neither in flight nor queued already.
  """
  @spec queue(map()) :: :ok
  def queue(%{"id" => id, "behind" => behind} = work) do
    File.mkdir_p!(queued_dir())
    File.write!(Path.join(queued_dir(), "#{id}.json"), Jason.encode!(keyless(work)))

    unless Enum.any?(story_works(), &(&1["id"] == behind)), do: release(behind)
    :ok
  end

  @doc """
  The names of every work this loop holds: in flight, queued, waiting for a
  slot, or stopped or waiting on its owner with its copy still here. What a
  server is told as the loop's `state` (`Workflow.Server`).
  """
  @spec held_names() :: [String.t()]
  def held_names do
    kept = for work <- story_works() ++ read_works(slot_dir()), do: work["id"]
    Enum.uniq(kept ++ Checkout.copies((Workflow.Manager.configured() || %{})["repo"]))
  end

  @doc """
  Every work in flight and every work queued (see `queue/1`), each its record as
  kept; a queued one has `"queued" => true`.
  """
  @spec story_works() :: [map()]
  def story_works do
    queued = for work <- read_works(queued_dir()), do: Map.put(work, "queued", true)
    read_works(works_dir()) ++ queued
  end

  defp read_works(dir) do
    for file <- Path.wildcard(Path.join(dir, "*.json")),
        {:ok, json} <- [File.read(file)],
        {:ok, %{} = work} <- [Jason.decode(json)],
        do: work
  end

  defp queued_dir, do: Path.join(works_dir(), "queued")

  # Each work queued behind `id` is taken off the queue and started, with the
  # manager's agents, whose keys were kept nowhere.
  defp release(id) do
    for file <- Path.wildcard(Path.join(queued_dir(), "*.json")),
        {:ok, json} <- [File.read(file)],
        {:ok, %{"behind" => ^id} = work} <- [Jason.decode(json)],
        File.rm(file) == :ok do
      agents = (Workflow.Manager.configured() || %{})["agents"]
      work = if agents, do: Map.put(work, "agents", agents), else: work
      Project.task(fn -> start(work) end)
    end

    :ok
  end

  # Landed by the loop, which tells the manager how, in the background so the
  # loop never waits on it.
  defp land(%{"id" => id, "kind" => kind} = work, how, ended \\ nil) do
    say(work, how)
    unfly(work, ended)
    close_browser(id)

    if manager = Workflow.Manager.configured(),
      do:
        Project.task(fn ->
          with "" <> outcome <- outcome(work, how, manager["hears_every_done"] == true),
               do: Workflow.Messages.say("manager", "workflow", notice(kind, id, how) <> outcome)
        end)
  end

  # A work done says what it left, so the manager can tell an empty one from a
  # real one. The manager handles what goes wrong, so a work that landed with
  # nothing left open is not said to it at all (nil), unless its settings ask to
  # hear every one (`"hears_every_done"`): one that landed nothing, or whose
  # reviewer left gaps, always is.
  defp outcome(%{"id" => id} = work, "done", every?) do
    %{note: note, gaps: gaps, landed: landed} =
      Checkout.outcome(work["repo"] || work["root"], id)

    if every? or gaps != [] or is_nil(landed) do
      landed =
        case landed do
          nil -> "Nothing landed."
          {commit, nil} -> "Landed as commit #{commit}."
          {commit, stat} -> "Landed as commit #{commit}: #{stat}."
        end

      "\n\n" <>
        landed <> "\nLast decision note: " <> (note || "none") <> left(gaps) <> said_by_ci(work)
    end
  end

  defp outcome(_work, _how, _every?), do: ""

  defp left([]), do: ""

  defp left(gaps),
    do:
      "\nGaps its reviewer left, yours to close or file:\n" <>
        Enum.map_join(gaps, "\n", &("- " <> &1))

  # What the ci event that finished the work said, as a skipped verdict says why
  # no ci ran; nothing where it said nothing, as a green one most often does.
  defp said_by_ci(%{"id" => id, "root" => root}) do
    with %{} = snapshot <- Checkout.snapshot(root, id),
         "" <> note <- ci_note(snapshot),
         do: "\nci: " <> note,
         else: (_none -> "")
  end

  defp said_by_ci(_no_copy), do: ""

  defp ci_note(snapshot) do
    case Workflow.Parts.found(snapshot, "ci") do
      %{"note" => "" <> note} -> note
      _none -> nil
    end
  end

  @doc """
  The path of the work's log at the tree its checkout is at now, nil where it
  has none: what a hand-in answers. See `Workflow.Checkout.log/1`.
  """
  @spec log(map()) :: String.t() | nil
  def log(%{"root" => root}), do: Checkout.log(root)
  # A copy not made yet is cut at the repository's tree: its log is there.
  def log(%{"repo" => repo, "id" => id}),
    do: Checkout.log(Checkout.root(repo, id)) || Checkout.log(repo)

  # One line appended to the log of the tree the work is at. A tree moved since
  # this process last wrote (an agent committed) has the old log's last line name
  # the new tree, so a reader can follow. A checkout taken away once done leaves
  # its last line in the log last written.
  defp say(%{"root" => root}, line) do
    last = Process.get({__MODULE__, :log, root})
    path = Checkout.log(root) || last

    if last && path != last do
      tree = path |> Path.dirname() |> Path.basename()
      Checkout.log(last, "the tree moved to #{tree}: the log goes on in #{path}")
    end

    if path do
      Process.put({__MODULE__, :log, root}, path)
      Checkout.log(path, line)
    end
  end

  # A work whose copy could not be made has no log to say it in.
  defp say(_no_copy, _line), do: nil

  @doc "Where works in flight are kept, one file each."
  @spec works_dir() :: String.t()
  def works_dir,
    do:
      Project.get(:works_dir) ||
        Application.get_env(:workflow, :default_works_dir) ||
        Path.join([System.user_home!(), ".workflow", "works"])

  # The same step again is a send-back. With the same note, as it was or as
  # already told again, nothing moved, and the agent is told so.
  defp again(%{name: name, note: note} = next, %{name: name, note: said}) do
    told = "#{@again}\n\n#{note}"
    next = Map.put(next, :back, true)
    if said in [note, told], do: %{next | note: told}, else: next
  end

  defp again(next, _step), do: next

  # The provider can end a turn in error (seen live: "Claude Code returned
  # tool_calls for an end_turn response"); told again once before the work is
  # stopped, since handing the same request in again is the only other way through.
  defp agent_turn(step, work) do
    case agents_run(step, work) do
      {decided, nil} ->
        decided

      {_decided, _error} ->
        case agents_run(step, work) do
          {decided, nil} -> decided
          {_decided, error} -> {:error, error}
        end
    end
  end

  # `Agents.run/2`, or what a test puts in its place. A turn of the product
  # manager or the architect is kept in `Workflow.Turns` while it runs, so a pull
  # can tell the server whether that agent is free (`free/0`); it goes with its process.
  # Groom does not count against the product manager.
  defp agents_run(step, %{"kind" => "groom"} = work),
    do: Application.get_env(:workflow, :agents_run, &Agents.run/2).(step, work)

  defp agents_run(%{actor: actor} = step, %{"id" => id} = work)
       when actor in [:product, :architect] do
    {:ok, _owner} = Registry.register(Workflow.Turns, {works_dir(), actor}, id)
    said = Application.get_env(:workflow, :agents_run, &Agents.run/2).(step, work)
    Registry.unregister_match(Workflow.Turns, {works_dir(), actor}, id)
    said
  end

  defp agents_run(step, work),
    do: Application.get_env(:workflow, :agents_run, &Agents.run/2).(step, work)

  # Seen live: an interview's checkout was gone by the time it landed, the
  # snapshot of it failed, and nothing it wrote was queued. Read from the repo.
  defp written(%{"id" => id} = work), do: Checkout.written(work["repo"] || work["root"], id)
end
