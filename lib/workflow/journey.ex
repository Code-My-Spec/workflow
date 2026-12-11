defmodule Workflow.Journey do
  @moduledoc """
  A journey: built one stage at a time. QA writes a failing test for the next
  untested stage (`specify`), the system runs the tests (`run`), a coder
  makes them pass (`work`), the system merges and checks (`certify`), a
  reviewer passes or fails it (`review`), the system runs the project's
  `just demo` (`demo`), the owner decides on the demo (`approve`), and the system merges it into the main copy (`promote`), then
  waits on its `ci` event. Approve waits on an event named "approve" as `ci` does.

  Everything a journey shares with a story is in `Workflow.Parts`. The
  snapshot adds `stages` (the work's own list) and `named` (the stage
  numbers already under test) to the checkout's own.
  """

  @behaviour Workflow.Template

  alias Workflow.Parts

  @word "stage"
  @key :stages
  @noun "journey"

  @make_demo "A journey goes to its owner only with a demo: add or fix the justfile's " <>
               "`demo` recipe so that `just demo <dir>` walks this journey once in a real " <>
               "browser, from the start, and saves a screenshot of the page each stage ends " <>
               "on into `<dir>`, named `<stage number>-<stage>.png` (`1-sign-in.png`). " <>
               "Commit it with the work."

  @impl true
  def steps, do: Workflow.Workflows.steps!(@noun)

  # An owner's rejection the coder has not had a turn with yet is kept under no
  # tree (`results["rejected"]`): it goes with whatever sends the work to the
  # coder, and any step for another agent or the owner is the coder's instead,
  # so the owner is not asked the same decision again before the coder answers.
  @impl true
  def status(step, snapshot) do
    case get_in(snapshot, [:results, "rejected"]) do
      nil -> walk(step, snapshot)
      note -> owed(walk(step, snapshot), step, note)
    end
  end

  defp owed(:done, _step, _note), do: :done
  defp owed({:to, "work", needs}, _step, note), do: {:to, "work", told(needs, note)}
  defp owed(needs, %{name: "work"}, note), do: told(needs, note)
  defp owed(needs, %{actor: :system}, _note), do: needs
  # Another agent's or the owner's step: what it would say is not the coder's.
  defp owed(_needs, _step, note), do: {:to, "work", %{note: note}}

  defp told(needs, note) do
    case needs[:note] do
      said when said in [nil, ""] -> Map.put(needs, :note, note)
      said -> if said =~ note, do: needs, else: Map.put(needs, :note, rejected(said, note))
    end
  end

  defp rejected(said, note), do: said <> "\n\nThe owner rejected the demo: " <> note

  # Done once an "approve" event is recorded, unless it rejects.
  defp walk(%{name: "approve"}, snapshot) do
    case Parts.found(snapshot, "approve") do
      %{"status" => "reject", "note" => note} ->
        {:to, "work", %{note: note}}

      %{} ->
        :done

      nil ->
        if snapshot[:approved],
          do: :done,
          else: %{note: "Waiting on the owner's decision on the demo. " <> demo(snapshot)}
    end
  end

  # A journey reaches its owner only with a demo to see (John, 2026-12-10). Seen
  # live: a project with no `demo` recipe sent a journey to approve with nothing
  # to click through. With no recipe, or one that left nothing, the coder makes one.
  defp walk(%{name: "demo"} = step, snapshot) do
    case {Parts.found(snapshot, "demo"), snapshot[:demo_files] || []} do
      {%{"status" => "none"}, _files} ->
        {:to, "work", %{note: "The project has no `demo` recipe. " <> @make_demo}}

      {%{"status" => "passed", "dir" => dir}, []} ->
        {:to, "work", %{note: "`just demo` left nothing in `#{dir}`. " <> @make_demo}}

      _other ->
        Parts.status(step, snapshot, @word, @key, @noun)
    end
  end

  defp walk(step, snapshot), do: Parts.status(step, snapshot, @word, @key, @noun)

  @impl true
  def perform("demo", %{"root" => root} = work, _snapshot),
    do: Workflow.Checkout.demo(root, work["project"], work["id"])

  # Promote comes only after the owner approved the demo: the landing merge
  # says so, in history, where the approval stays with what it approved.
  def perform("promote", %{"root" => root, "id" => id}, snapshot),
    do: Workflow.Checkout.promote(root, snapshot, id, ["Demo-Approved: #{id}"])

  def perform(name, work, snapshot), do: Parts.perform(name, work, snapshot)

  @impl true
  def observe(work, snapshot) do
    dir = get_in(snapshot, [:results, snapshot[:head], "demo", "dir"])

    @key
    |> Parts.observe(@word, work, snapshot)
    |> Map.merge(%{
      checkout: Path.join(work["root"], work["project"] || "."),
      demo_files: files(dir),
      approved: approved?(work, snapshot)
    })
  end

  # An approval kept at an earlier tree still counts when no path changed since
  # is one of the work's own changes against main: only main's merge came in.
  defp approved?(%{"root" => root}, %{head: head, main: main, results: results} = snapshot)
       when is_binary(main) do
    is_nil(Parts.found(snapshot, "approve")) and
      Enum.any?(results, fn
        {tree, %{"approve" => %{} = approve}} when tree != head ->
          approve["status"] != "reject" and
            Workflow.Checkout.only_main_since?(root, tree, main)

        _other ->
          false
      end)
  end

  defp approved?(_work, _snapshot), do: false

  defp files(nil), do: []

  defp files(dir),
    do:
      dir |> Path.join("**/*") |> Path.wildcard() |> Enum.filter(&File.regular?/1) |> Enum.sort()

  # Where the owner sees the demo: what `just demo` left (`walk/2` sends a work
  # whose demo left nothing back to its coder).
  defp demo(snapshot),
    do:
      "`just demo` left: " <> Enum.map_join(snapshot[:demo_files] || [], ", ", &"`#{&1}`") <> "."
end
