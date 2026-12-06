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
  # An agent that decides: its verdict at this tree.
  def status(%{kind: "agent", agent: %{decides: true}} = step, snapshot) do
    case found(snapshot, step.name) do
      %{"status" => "pass"} ->
        :done

      %{"status" => "fail", "note" => note} ->
        back(step, "failed", %{note: "The #{step.name} failed: #{note}"})

      nil ->
        %{note: step[:note] || "Review the work against the branch `#{snapshot[:main]}`."}
    end
  end

  # An agent that writes: done once the branch has a commit of its own. Merged,
  # the branch has none again: that is done, not unstarted.
  def status(%{kind: "agent"} = step, %{commits: 0} = snapshot) do
    if merged?(snapshot), do: :done, else: %{note: step[:note]}
  end

  def status(%{kind: "agent"}, _snapshot), do: :done

  def status(%{kind: "recipe"} = step, snapshot) do
    case found(snapshot, step.name) do
      # Passed, or the project has no such recipe (a demo).
      %{"status" => status} when status in ["passed", "none"] -> :done
      %{"status" => "failed", "note" => note} -> back(step, "failed", %{note: note})
      nil -> %{}
    end
  end

  def status(%{kind: "merge"} = step, snapshot) do
    case found(snapshot, step.name) do
      %{"status" => "promoted"} ->
        :done

      %{"status" => "refused", "note" => note} ->
        back(step, "refused", %{note: note})

      %{"status" => "conflicted", "note" => note} ->
        back(step, "conflicted", %{note: note, stop: true})

      nil ->
        %{}
    end
  end

  def status(%{kind: "wait", name: "ci"} = step, snapshot),
    do: Workflow.Parts.ci(snapshot, Map.fetch!(step.on, "red"))

  # A person's decision: done once its event is recorded, unless it rejects.
  def status(%{kind: "wait"} = step, snapshot) do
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
    do: Enum.any?(results, &match?({_tree, %{"promote" => %{"status" => "promoted"}}}, &1))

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

  defp merged?(%{head: head, results: results}),
    do: Enum.any?(Map.get(results, head, %{}), &match?({_step, %{"status" => "promoted"}}, &1))

  defp found(%{head: head, results: results}, step), do: get_in(results, [head, step])
end
