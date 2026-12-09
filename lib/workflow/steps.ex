defmodule Workflow.Steps do
  @moduledoc """
  A kind of work whose workflow file says everything: each step names its
  `kind` (`agent`, `recipe`, `merge` or `wait`) and, under `on`, the step a
  failed outcome goes back to. This module knows the kinds and nothing of what
  the work is.

  The snapshot is `%{head, commits, results}`: the checkout's tree, how many
  commits of its own it has, and what was found at each tree, by step.
  """

  @behaviour Workflow.Template

  @kinds ~w(agent recipe merge wait)

  @doc "The step kinds a workflow file may name."
  def kinds, do: @kinds

  @impl true
  def steps,
    do: raise(ArgumentError, "Workflow.Steps runs a workflow file: use {Workflow.Steps, kind}")

  @impl true
  # A work whose agent passed it with nothing to change (`unchanged?/1`) has
  # nothing to review, merge or wait on ci for: its recipes still run, as the
  # evidence that the tree it left alone is sound.
  def status(step, snapshot) do
    if skipped?(step) and unchanged?(snapshot), do: :done, else: status!(step, snapshot)
  end

  defp skipped?(%{kind: kind}) when kind in ["merge", "wait"], do: true
  defp skipped?(%{kind: "agent", agent: %{decides: true}}), do: true
  defp skipped?(_step), do: false

  # An agent that decides: its verdict at this tree.
  defp status!(%{kind: "agent", agent: %{decides: true}} = step, snapshot) do
    case found(snapshot, step.name) do
      %{"status" => "pass"} ->
        :done

      %{"status" => "fail", "note" => note} ->
        back(step, "failed", %{note: "The #{step.name} failed: #{note}"})

      nil ->
        if landed_whole?(snapshot),
          do: :done,
          else: %{note: step[:note] || "Review the work against the branch `#{snapshot[:main]}`."}
    end
  end

  # An agent that writes: done once the branch has a commit of its own. Merged,
  # the branch has none again: that is done, not unstarted.
  defp status!(%{kind: "agent"} = step, %{commits: 0} = snapshot) do
    if landed?(snapshot) or unchanged?(snapshot), do: :done, else: %{note: step[:note]}
  end

  defp status!(%{kind: "agent"}, _snapshot), do: :done

  defp status!(%{kind: "recipe"} = step, snapshot) do
    case found(snapshot, step.name) do
      # Passed, or the project has no such recipe (a demo).
      %{"status" => status} when status in ["passed", "none"] -> :done
      %{"status" => "failed", "note" => note} -> back(step, "failed", %{note: note})
      nil -> if landed_whole?(snapshot), do: :done, else: %{}
    end
  end

  defp status!(%{kind: "merge"} = step, snapshot) do
    case found(snapshot, step.name) do
      %{"status" => "promoted"} ->
        :done

      %{"status" => "refused", "note" => note} ->
        back(step, "refused", %{note: note})

      %{"status" => "conflicted", "note" => note} ->
        back(step, "conflicted", %{note: note, stop: true})

      nil ->
        if landed_whole?(snapshot), do: :done, else: %{}
    end
  end

  defp status!(%{kind: "wait", name: "ci"} = step, snapshot),
    do: Workflow.Parts.ci(snapshot, Map.fetch!(step.on, "red"))

  # A person's decision: done once its event is recorded, unless it rejects.
  defp status!(%{kind: "wait"} = step, snapshot) do
    case found(snapshot, step.name) do
      %{"status" => "reject", "note" => note} ->
        back(step, "reject", %{note: note})

      %{} ->
        :done

      nil ->
        # Seen live: a red ci after the merge sent the repair back for a second
        # approval of work already on main. A work that landed is asked once.
        if landed?(snapshot),
          do: :done,
          else: %{
            note:
              Enum.join(
                [step[:note] || "Waiting on the owner's decision." | handed(snapshot)],
                "\n\n"
              )
          }
    end
  end

  defp landed?(%{results: results}),
    do: Enum.any?(results, fn {_tree, at} -> promoted?(at) end)

  # Seen live: the server reads the page's name from what was handed in, and the
  # report at the owner's step carried only the waiting note, so it found none.
  defp handed(snapshot) do
    with %{"step" => by} <- found(snapshot, "by"),
         %{"note" => "" <> note} <- found(snapshot, by),
         do: [note],
         else: (_none -> [])
  end

  # The architect's works change no code: they are held to the structure file
  # and the plan's rules by the plugins' checks alone, not to the project's
  # whole certify. Seen live (2026-12-06): with main red for a test the
  # architect could not write, two plans were sent back nine times with
  # "recipe `static` failed" and stalled until main was fixed.
  @checks_only ~w(plan survey)

  @impl true
  def perform("certify", %{"root" => root, "kind" => kind} = work, snapshot)
      when kind in @checks_only do
    Workflow.Checkout.checks(
      root,
      work["project"],
      snapshot.main,
      kind,
      %{"status" => "passed"},
      work["id"]
    )
  end

  def perform("certify", %{"root" => root} = work, snapshot) do
    case Workflow.Checkout.certify(root, snapshot, work["project"], work["id"]) do
      %{"status" => "passed"} = passed ->
        Workflow.Checkout.checks(
          root,
          work["project"],
          snapshot.main,
          work["kind"],
          passed,
          work["id"]
        )

      failed ->
        failed
    end
  end

  def perform("promote", %{"root" => root} = work, snapshot),
    do: Workflow.Checkout.promote(root, snapshot, work["id"])

  defp back(step, outcome, needs), do: {:to, Map.fetch!(step.on, outcome), needs}

  # Landed at another tree, with nothing of its own since: its copy took a
  # newer main, and at this tree its steps before ci are done and its ci event
  # decides. Results are kept by tree, so such a work had none at its new tree
  # and read as never started. Seen live (issue 721ba773): a landed issue whose
  # first ci was red was sent back to fix with nothing to fix, even after a
  # green ci. At the tree it landed at, a result that is not there is run as
  # ever. A work handed out anew forgets what it kept
  # (`Workflow.Checkout.anew/2`), so a run of its own is not taken for landed.
  defp landed_whole?(%{commits: 0, head: head, results: results} = snapshot),
    do: not promoted?(Map.get(results, head)) and landed?(snapshot)

  defp landed_whole?(_snapshot), do: false

  defp promoted?(%{} = at), do: Enum.any?(at, &match?({_step, %{"status" => "promoted"}}, &1))
  defp promoted?(_none), do: false

  # Whether an agent that writes passed the work with nothing of its own on the
  # branch, saying why: the only pass there is at such a tree, since a reviewer is
  # asked only once something is written. Seen in the first Dioxus drill
  # (2026-12-09): a task set to verify a journey found it sound, changed no file,
  # and was sent back for a commit until it waited on its owner.
  defp unchanged?(%{commits: 0, head: head, results: results} = snapshot) do
    not landed?(snapshot) and
      Enum.any?(Map.get(results, head) || %{}, fn {_step, result} ->
        match?(%{"status" => "pass", "note" => "" <> note} when note != "", result)
      end)
  end

  defp unchanged?(_snapshot), do: false

  defp found(%{head: head, results: results}, step), do: get_in(results, [head, step])
end
