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
        "Never change a story file, this #{noun}'s included.\n\n"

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
          "the branch you are told (`git diff <branch>...HEAD`). Does it meet its #{key}, " <>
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

  defp status!(%{name: "certify"}, snapshot, _word, _key, _noun) do
    case found(snapshot, "certify") do
      %{"status" => "passed"} -> :done
      %{"status" => "failed", "note" => note} -> {:to, "work", %{note: note}}
      nil -> %{}
    end
  end

  defp status!(%{name: "review"}, snapshot, _word, _key, noun) do
    case found(snapshot, "review") do
      %{"status" => "pass"} ->
        :done

      %{"status" => "fail", "note" => note} ->
        {:to, "work", %{note: "The review failed: #{note}"}}

      nil ->
        %{note: "Review the #{noun} against the branch `#{snapshot[:main]}`."}
    end
  end

  defp status!(%{name: "promote"}, snapshot, _word, _key, _noun) do
    case found(snapshot, "promote") do
      %{"status" => "promoted"} -> :done
      %{"status" => "refused", "note" => note} -> {:to, "work", %{note: note}}
      %{"status" => "conflicted", "note" => note} -> {:to, "work", %{note: note, stop: true}}
      nil -> %{}
    end
  end

  @doc """
  The `ci` step, after promote: done once a ci event is recorded at the tree,
  green, flaky or skipped (no ci runs for the project; its note is the done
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

  def perform("certify", %{"root" => root} = work, snapshot),
    do: Workflow.Checkout.certify(root, snapshot, work["project"], work["id"])

  def perform("promote", %{"root" => root} = work, snapshot),
    do: Workflow.Checkout.promote(root, snapshot, work["id"])

  def observe(key, word, %{"id" => id} = work, snapshot) do
    ids = scenarios(work)

    %{named: named(work, id, word, ids), id: id}
    |> Map.merge(committed(work, id, word, ids, snapshot))
    |> Map.put(key, work[Atom.to_string(key)])
  end

  defp specify_note(n, snapshot, word, key) do
    parts = Map.fetch!(snapshot, key)

    %{
      note:
        "Write one test for #{word} #{n}, with the text \"#{snapshot.id}: #{word} #{n}\" " <>
          "in its name: #{inspect(Enum.at(parts, n - 1))}. It must fail against the code " <>
          "as it stands.",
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
    Enum.find(1..length(parts)//1, &(&1 not in snapshot.named))
  end

  # No git: a part's tests are read straight off the tree that is checked out.
  defp named(%{"root" => root} = work, id, word, ids) do
    dir = root |> Path.join(work["project"] || ".") |> Path.join("test")

    dir
    |> Path.join("**/*")
    |> Path.wildcard()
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

  # The story's scenario ids, in its criteria's order; none for a work with no rules.
  defp scenarios(%{"rules" => rules}) when is_list(rules),
    do:
      for(%{} = rule <- rules, %{} = scenario <- List.wrap(rule["scenarios"]), do: scenario["id"])

  defp scenarios(_work), do: []

  # The parts whose test a commit on the branch since it was cut from main added,
  # whichever turn made it; none when that cannot be read, and nothing with no main branch.
  defp committed(%{"root" => root} = work, id, word, ids, %{main: main}) when is_binary(main) do
    test = Path.join(work["project"] || ".", "test")
    args = ["log", "-p", "--no-merges", "--format=", "#{main}..HEAD", "--", test]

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
