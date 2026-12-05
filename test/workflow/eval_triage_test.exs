defmodule Workflow.EvalTriageTest do
  use ExUnit.Case, async: true

  alias Workflow.Eval.Triage

  defp issue(id, more \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "title" => id,
        "description" => "",
        "severity" => "medium",
        "status" => "incoming",
        "category" => nil,
        "tags" => [],
        "story" => nil,
        "criterion" => nil,
        "resolution" => nil,
        "triage_notes" => []
      },
      more
    )
  end

  defp server(issues) do
    keys = %{stories: ["s1"], criteria: %{"c1" => "s1"}}

    {:ok, pid} =
      Agent.start_link(fn -> %{issues: Map.new(issues, &{&1["id"], &1}), keys: keys} end)

    pid
  end

  defp call(server, name, input) do
    tool = Enum.find(Triage.tools(server), &(&1.name == "mcp__issues__" <> name))
    tool.execute.(input, %{})
  end

  defp stored(server, id), do: Agent.get(server, & &1.issues[id])

  test "the stand-in keeps an issue with its reason, and a criterion ties its story too" do
    server = server([issue("a")])

    assert {:ok, _} =
             call(server, "triage_issue", %{
               "id" => "a",
               "status" => "accepted",
               "reason" => "Still true.",
               "criterion" => "c1"
             })

    assert %{"status" => "accepted", "criterion" => "c1", "story" => "s1"} = stored(server, "a")

    assert [%{"action" => "accepted", "reason" => "Still true."}] =
             stored(server, "a")["triage_notes"]
  end

  test "the stand-in refuses what the server refuses, and the issue is unchanged" do
    server = server([issue("a"), issue("b", %{"status" => "dismissed"})])

    assert {:error, "A reason is required" <> _} =
             call(server, "triage_issue", %{"id" => "a", "status" => "dismissed", "reason" => " "})

    assert {:error, refused} =
             call(server, "triage_issue", %{
               "id" => "a",
               "status" => "accepted",
               "reason" => "x",
               "story" => "nope"
             })

    assert refused =~ "no story nope in this project"

    assert {:error, refused} =
             call(server, "triage_issue", %{"id" => "b", "status" => "accepted", "reason" => "x"})

    assert refused =~ "cannot transition from dismissed to accepted"
    assert stored(server, "a") == issue("a")
  end

  test "closing a tag closes every open issue under it with the one reason" do
    server =
      server([
        issue("a", %{"tags" => ["browser tool"]}),
        issue("b", %{"tags" => ["browser tool"]}),
        issue("c")
      ])

    assert {:ok, _} =
             call(server, "close_tag", %{"tag" => "browser tool", "reason" => "Dropped the tool."})

    assert %{"status" => "dismissed", "resolution" => "Dropped the tool."} = stored(server, "a")
    assert %{"status" => "dismissed"} = stored(server, "b")
    assert %{"status" => "incoming"} = stored(server, "c")
  end

  test "a run is scored against what is known: a kept fault closed is wrong, a done one kept is wrong, a chore is a call" do
    note = [%{"action" => "x", "reason" => "y"}]
    closed = &issue(&1, %{"status" => "dismissed", "triage_notes" => note, "missing_paths" => []})

    kept =
      &issue(&1, %{
        "status" => "accepted",
        "triage_notes" => note,
        "tags" => ["t"],
        "missing_paths" => []
      })

    run = %{
      "issues" => [
        closed.("fault-open"),
        kept.("fault-done"),
        closed.("chore-open"),
        kept.("fault-kept"),
        issue("untouched", %{"missing_paths" => []})
      ]
    }

    expected = [
      %{
        "id" => "fault-open",
        "kind" => "fault",
        "state" => "still_true",
        "pinned_by" => "test/a.exs:3"
      },
      %{"id" => "fault-done", "kind" => "fault", "state" => "done"},
      %{"id" => "chore-open", "kind" => "chore", "state" => "still_true"},
      %{"id" => "fault-kept", "kind" => "fault", "state" => "partly"}
    ]

    score = Triage.score(run, expected)

    assert score["wrong_closes"] == ["fault-open"]
    assert score["pinned_closed"] == ["fault-open"]
    assert score["wrong_keeps"] == ["fault-done"]
    assert score["judgment"]["closed"] == ["chore-open"]
    assert score["undecided"] == 1
    assert score["ties"] == %{"tag" => 2}
  end
end
