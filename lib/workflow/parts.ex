defmodule Workflow.Parts do
  @moduledoc """
  What a story and a journey share: built one part at a time. QA writes a
  failing test for the next untested part (`specify`), the system runs the
  tests (`run`), a coder makes them pass (`work`), the system merges and
  checks (`certify`), a reviewer passes or fails it (`review`), and the
  system merges it into the main copy (`promote`).

  Every function here is parameterised by the word for a part ("criterion"
  or "stage"), the key its list comes under in the work (`:criteria` or
  `:stages`), and the noun for the thing ("story" or "journey"), where they
  differ.
  """

  # Seen live: the other story files in the checkout (.code_my_spec/stories/*.yml,
  # or stories/*.yml in an older project) are readable, and a coder built, and a
  # reviewer judged by, a neighbouring story's criteria.
  defp own(noun),
    do:
      "Your work is this #{noun}'s criteria, as your first message gives them, and nothing " <>
        "from another story file: the other `.code_my_spec/stories/*.yml` and " <>
        "`stories/*.yml` in the checkout are other works', not yours to build or judge by. " <>
        "Never change a story or journey file, this #{noun}'s included: the product manager " <>
        "writes those, and a change to one is left out when your work is merged.\n\n"

  def qa(word, noun) do
    %{
      tools: [:read, :edit, :write, :bash],
      decides: :may,
      decision:
        "Record that the code already meets the #{word}: pass, with a note saying it was " <>
          "already met and why. Commit a test for it first: it counts as met only when " <>
          "that test passes.",
      brief:
        "You write one test for the next #{word} of this #{noun} that has no test yet, " <>
          "with the text \"<id>: #{word} N\" in the test's name, and commit it with git. " <>
          "Where the #{word} names a scenario, tag the test with it too, on the line above: " <>
          "`@tag criterion: \"<scenario id>\"`. " <>
          "It must fail against the code as it stands. If the code already does what the " <>
          "#{word} asks, keep the honest test, commit it, and call `decide` with pass and " <>
          "why: never weaken or twist a test to make it fail.\n\n" <>
          own(noun)
    }
  end

  def coder(noun) do
    %{
      tools: [:read, :edit, :write, :bash],
      brief:
        "You are the coder on one #{noun} in this checkout. Make its failing tests pass, " <>
          "commit with git, then end your turn.\n\n" <> own(noun)
    }
  end

  def reviewer(noun, key) do
    %{
      tools: [:read, :bash],
      decides: true,
      brief:
        "You review one #{noun} in this checkout, and change nothing. Read the diff since " <>
          "the branch you are told (`git diff <branch>...HEAD`). To run a test, use the " <>
          "project's recipe, `just run \"$(mktemp -d)\"` (with what its justfile takes after " <>
          "the folder, such as a filter), never the bare test tool: the recipe sets what the " <>
          "tests need, such as their database. Does it meet its #{key}, " <>
          "and does each have a test that fails without it? Then call `decide` once: pass, " <>
          "or fail with a note saying what must change.\n\n" <> own(noun)
    }
  end

  # Seen live: a journey handed in again without its stages had none in its
  # snapshot, and `next_unnamed/2` crashed the loop with `length(nil)`, and every
  # look at it too. A work with no parts is stopped, saying so, at its first step;
  # an empty list once a part is named is left to walk on (see story_test).
  def status(step, snapshot, word, key, noun) do
    case {Map.get(snapshot, key), snapshot[:named]} do
      {[_ | _], _named} -> status!(step, snapshot, word, key, noun)
      {[], [_ | _]} -> status!(step, snapshot, word, key, noun)
      _none -> %{note: "this #{noun} has no #{key}; hand it in again with its #{key}", stop: true}
    end
  end

  # Nothing is named yet: send qa after the first part.
  defp status!(%{name: "specify"}, %{named: []} = snapshot, word, key, _noun),
    do: specify_note(1, snapshot, word, key)

  defp status!(%{name: "specify"}, snapshot, word, key, _noun) do
    case run(snapshot) do
      %{"status" => "passed"} ->
        # Fresh off specify and already green: the new test asserts nothing new,
        # unless qa said the code already meets the part.
        met? = found(snapshot, "specify")["status"] == "pass"

        cond do
          by(snapshot) == "specify" and not met? ->
            n = List.last(snapshot.named)

            %{
              note:
                "The test for #{word} #{n} passes already. Make it assert what is not built " <>
                  "yet, or, if the code already meets the #{word}, commit the test and call " <>
                  "`decide` with pass and why.",
              stage: n
            }

          # qa called the part already met but committed nothing, in this turn or an
          # earlier one on the branch: no test backs it.
          by(snapshot) == "specify" and met? and not committed?(snapshot) and
              List.last(snapshot.named) not in Map.get(snapshot, :committed, []) ->
            n = List.last(snapshot.named)

            %{
              note:
                "You called #{word} #{n} already met but committed no test. Write a test " <>
                  "for it, with the text \"#{snapshot.id}: #{word} #{n}\" in its name, " <>
                  "commit it with git, and call `decide` with pass and why.",
              stage: n
            }

          true ->
            case next_unnamed(snapshot, key) do
              nil -> :done
              n -> specify_note(n, snapshot, word, key)
            end
        end

      _not_passed_yet ->
        :done
    end
  end

  defp status!(%{name: "run"}, snapshot, _word, _key, _noun) do
    if run(snapshot), do: :done, else: %{}
  end

  defp status!(%{name: "work"}, snapshot, _word, _key, _noun) do
    case run(snapshot) do
      %{"status" => "failed", "note" => note} -> %{note: note}
      _passed_or_absent -> :done
    end
  end

  # A step that names its kind says its own outcomes in the workflow file.
  defp status!(%{kind: _kind} = step, snapshot, _word, _key, _noun),
    do: Workflow.Steps.status(step, snapshot)

  defp status!(step, _snapshot, _word, _key, _noun),
    do: %{note: "the workflow file gives the step #{step.name} no kind", stop: true}

  @doc """
  The `ci` step, after promote: done once a ci event is recorded at the tree,
  green or skipped (no ci runs for the project; its note is the done
  note, see `Workflow.Run.look/1`). Red goes back to the `back` step with the failing tests, as a
  failed certify does. With none yet, the work waits on it: an old server never
  sends one, and the manager releases the work by hand.
  """
  def ci(snapshot, back) do
    case found(snapshot, "ci") do
      %{"verdict" => "red"} = ci ->
        failing = Enum.map_join(List.wrap(ci["failing"]), "", &"\n- #{&1}")

        {:to, back,
         %{
           note:
             "ci failed at the commit this work landed as (#{ci["commit"]}), tree " <>
               "#{ci["tree"]}. The failing tests:#{failing}\n\nFix them here, and commit."
         }}

      %{} ->
        :done

      nil ->
        %{note: "Waiting on ci at the commit this work landed as."}
    end
  end

  @doc "The step every template ends with: done once its event, `ci`, is recorded."
  def ci_step, do: %{name: "ci", actor: :external}

  def perform("run", %{"root" => root} = work, _snapshot),
    do: Workflow.Checkout.test(root, work["project"], work["id"])

  # Then the plugins' own checks for the kind, as an issue's or a task's certify
  # runs them: a stack's plugin holds a story to its plan there.
  def perform("certify", %{"root" => root} = work, snapshot) do
    with %{"status" => "passed"} = passed <-
           Workflow.Checkout.certify(root, snapshot, work["project"], work["id"]) do
      Workflow.Checkout.checks(
        root,
        work["project"],
        snapshot.main,
        work["kind"],
        passed,
        work["id"]
      )
    end
  end

  def perform("promote", %{"root" => root} = work, snapshot),
    do: Workflow.Checkout.promote(root, snapshot, work["id"])

  def observe(key, word, %{"id" => id} = work, snapshot) do
    ids = scenarios(work)

    %{named: named(work, id, word, ids), id: id}
    |> Map.merge(deferred(work, word))
    |> Map.merge(committed(work, id, word, ids, snapshot))
    |> Map.put(key, work[Atom.to_string(key)])
  end

  # The stages the architect's plan defers: a `per_criterion` entry with a
  # `deferred` reason, by the stage's place in the journey's file. QA is not sent
  # after a test for one. Seen live (2026-12-07): the plan said a journey's last
  # stage waited on another story; QA was still asked for its walk, the reviewer
  # failed the build for it, the coder took it out, QA put it back, and the work
  # parked. A story's scenarios are not deferred here: `enforce` says which are built.
  defp deferred(%{"root" => root, "id" => id} = work, "stage") do
    here = Path.join(root, work["project"] || ".")

    with {:ok, plan} <- File.read(Path.join(here, ".code_my_spec/plans/#{id}.json")),
         {:ok, %{"per_criterion" => [_ | _] = placed}} <- Jason.decode(plan),
         {:ok, journey} <- File.read(Path.join(here, ".code_my_spec/journeys/#{id}.yml")) do
      waiting = for %{"id" => stage, "deferred" => "" <> why} <- placed, why != "", do: stage

      numbers =
        ~r/^\s*- id:\s*["']?([^\s"'#]+)/m
        |> Regex.scan(journey)
        |> Enum.with_index(1)
        |> Enum.flat_map(fn {[_, stage], n} -> if stage in waiting, do: [n], else: [] end)

      %{deferred: numbers}
    else
      _no_plan -> %{deferred: []}
    end
  end

  defp deferred(_work, _word), do: %{}

  defp specify_note(n, snapshot, word, key) do
    parts = Map.fetch!(snapshot, key)

    %{
      note:
        "No test here has \"#{snapshot.id}: #{word} #{n}\" in its name, which is how " <>
          "the test for #{word} #{n} is found; one named otherwise is not counted. Write " <>
          "that test, or rename the one there is: #{inspect(Enum.at(parts, n - 1))}. A new " <>
          "one must fail against the code as it stands.",
      stage: n
    }
  end

  defp run(%{head: head, results: results}), do: get_in(results, [head, "run"])
  defp by(%{head: head, results: results}), do: get_in(results, [head, "by", "step"])

  # Whether the step that made the tree committed anything: the branch has more
  # commits than it had when that step began (none, if that was not kept).
  defp committed?(%{head: head, results: results} = snapshot) do
    from = get_in(results, [head, "by", "from"]) || 0
    Map.get(snapshot, :commits, 0) > from
  end

  def found(%{head: head, results: results}, step), do: get_in(results, [head, step])

  defp next_unnamed(snapshot, key) do
    parts = Map.fetch!(snapshot, key)
    deferred = Map.get(snapshot, :deferred, [])
    Enum.find(1..length(parts)//1, &(&1 not in snapshot.named and &1 not in deferred))
  end

  # No git: a part's tests are read straight off the tree that is checked out.
  defp named(%{"root" => root} = work, id, word, ids) do
    here = Path.join(root, work["project"] || ".")

    Workflow.Plugin.tests()
    |> Enum.flat_map(&Path.wildcard(Path.join([here, &1, "**/*"])))
    |> Enum.filter(&File.regular?/1)
    |> Enum.flat_map(&numbers(File.read!(&1), id, word, ids))
    |> Enum.uniq()
    |> Enum.sort()
  end

  # A part's test names it by number ("<id>: criterion 2") or, a story's
  # scenario, by its id (`@tag criterion: "<scenario id>"`), which is what its
  # enforcement reads.
  defp numbers(text, id, word, ids) do
    numbered =
      ~r/#{Regex.escape(id)}: #{word} (\d+)/
      |> Regex.scan(text)
      |> Enum.map(fn [_, n] -> String.to_integer(n) end)

    tagged =
      for {"" <> scenario, n} <- Enum.with_index(ids, 1),
          text =~ ~s(criterion: "#{scenario}"),
          do: n

    numbered ++ tagged
  end

  # The story's built scenarios' ids, in its criteria's order; none for a work with no rules.
  defp scenarios(%{"rules" => rules}) when is_list(rules),
    do: for(rule <- rules, scenario <- Workflow.StoryFile.built(rule), do: scenario["id"])

  defp scenarios(_work), do: []

  # The parts whose test a commit on the branch since it was cut from main added,
  # whichever turn made it; none when that cannot be read, and nothing with no main branch.
  defp committed(%{"root" => root} = work, id, word, ids, %{main: main}) when is_binary(main) do
    tests = Enum.map(Workflow.Plugin.tests(), &Path.join(work["project"] || ".", &1))
    args = ["log", "-p", "--no-merges", "--format=", "#{main}..HEAD", "--"] ++ tests

    with true <- File.dir?(root),
         {log, 0} <-
           Workflow.Checkout.cmd("git", args, [cd: root, stderr_to_stdout: true], &System.cmd/3) do
      added =
        log
        |> String.split("\n")
        |> Enum.filter(&String.starts_with?(&1, "+"))
        |> Enum.join("\n")

      %{committed: added |> numbers(id, word, ids) |> Enum.uniq()}
    else
      _unread -> %{committed: []}
    end
  end

  defp committed(_work, _id, _word, _ids, _snapshot), do: %{}
end
