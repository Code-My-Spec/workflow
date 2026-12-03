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

  test "a page design is one designer: a round, then the design step for the edit, the checks, the owner's decision, then main" do
    assert %{name: "interview", actor: :designer} = current(0, %{}, [])
    assert %{name: "answers"} = current(0, %{}, [@round])

    answered = [Map.put(@round, "answers", [])]
    assert %{name: "design", actor: :designer, note: note} = current(0, %{}, answered)
    assert note =~ "The person answered"

    # A pass begun before the step had its own name passed as `interview`.
    old = %{"interview" => %{"status" => "pass"}}
    assert %{name: "certify"} = current(1, old, answered)

    passed = %{"design" => %{"status" => "pass"}}
    assert %{name: "certify", actor: :system} = current(1, passed, answered)

    certified =
      Map.merge(passed, %{
        "certify" => %{"status" => "passed"},
        "design" => %{"status" => "pass", "note" => "Design-Pass: lib/home.ex"},
        "by" => %{"step" => "design"}
      })

    assert %{name: "approve", actor: :owner, note: note} = current(1, certified, answered)
    assert note =~ "before and after"
    assert note =~ "Design-Pass: lib/home.ex"

    approved = Map.put(certified, "approve", %{"status" => "approve"})
    assert %{name: "promote"} = current(1, approved, answered)
  end

  test "a repair after a red ci lands on the approval the work landed under" do
    repaired = %{
      "interview" => %{"status" => "pass"},
      "design" => %{"status" => "pass"},
      "certify" => %{"status" => "passed"},
      "by" => %{"step" => "design"}
    }

    landed = %{"approve" => %{"status" => "approve"}, "promote" => %{"status" => "promoted"}}

    assert %{name: "promote"} =
             Workflow.current(@kind, %{
               head: "h",
               main: "trunk",
               commits: 1,
               results: %{
                 "h" => repaired,
                 "old" => landed,
                 "rounds" => [Map.put(@round, "answers", [])]
               }
             })
  end

  test "a failed check and the owner's rejection both go back to the designer with what was said" do
    answered = [Map.put(@round, "answers", [])]
    passed = %{"design" => %{"status" => "pass"}}

    failed =
      Map.put(passed, "certify", %{"status" => "failed", "note" => "a colour set in the page"})

    assert %{name: "design", note: "a colour set in the page"} = current(1, failed, answered)

    rejected =
      Map.merge(passed, %{
        "certify" => %{"status" => "passed"},
        "approve" => %{"status" => "reject", "note" => "too cramped on a phone"}
      })

    assert %{name: "design", note: "too cramped on a phone"} = current(1, rejected, answered)
  end
end
