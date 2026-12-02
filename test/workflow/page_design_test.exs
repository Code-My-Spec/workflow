defmodule Workflow.PageDesignTest do
  use ExUnit.Case, async: true

  @kind Workflow.Run.template("page-design")
  @round %{"round" => 1, "url" => "u", "questions" => []}

  defp current(commits, found, rounds),
    do:
      Workflow.current(@kind, %{
        head: "h",
        main: "trunk",
        commits: commits,
        results: %{"h" => found, "rounds" => rounds}
      })

  test "a page design is one designer: a round, the edit, the checks, the owner's decision, then main" do
    assert %{name: "interview", actor: :designer} = current(0, %{}, [])
    assert %{name: "answers"} = current(0, %{}, [@round])

    answered = [Map.put(@round, "answers", [])]
    assert %{name: "interview"} = current(0, %{}, answered)

    passed = %{"interview" => %{"status" => "pass"}}
    assert %{name: "certify", actor: :system} = current(1, passed, answered)

    certified = Map.put(passed, "certify", %{"status" => "passed"})
    assert %{name: "approve", actor: :owner, note: note} = current(1, certified, answered)
    assert note =~ "before and after"

    approved = Map.put(certified, "approve", %{"status" => "approve"})
    assert %{name: "promote"} = current(1, approved, answered)
  end

  test "a failed check and the owner's rejection both go back to the designer with what was said" do
    answered = [Map.put(@round, "answers", [])]
    passed = %{"interview" => %{"status" => "pass"}}

    failed =
      Map.put(passed, "certify", %{"status" => "failed", "note" => "a colour set in the page"})

    assert %{name: "interview", note: "a colour set in the page"} = current(1, failed, answered)

    rejected =
      Map.merge(passed, %{
        "certify" => %{"status" => "passed"},
        "approve" => %{"status" => "reject", "note" => "too cramped on a phone"}
      })

    assert %{name: "interview", note: "too cramped on a phone"} = current(1, rejected, answered)
  end
end
