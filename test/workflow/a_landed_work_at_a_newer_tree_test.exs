defmodule Workflow.ALandedWorkAtANewerTreeTest do
  # Issue 721ba773. Seen live: a landed issue whose first ci was red kept going
  # back to fix. Results are kept by tree, so once its copy took a newer main
  # it had no "promoted" at its tree and read as never started, even after a
  # green ci.
  use ExUnit.Case, async: true

  @issue {Workflow.Steps, "issue"}

  defp snapshot(commits, results),
    do: %{head: "t2", main: "main", commits: commits, dirty?: false, results: results}

  @landed %{
    "certify" => %{"status" => "passed"},
    "review" => %{"status" => "pass"},
    "promote" => %{"status" => "promoted"},
    "ci" => %{"verdict" => "red", "commit" => "c1", "tree" => "t1", "failing" => ["a test"]}
  }

  test "a landed work whose copy took a newer main waits on ci there, not at fix" do
    assert %{name: "ci"} = Workflow.current(@issue, snapshot(0, %{"t1" => @landed}))
  end

  test "a green ci at the newer tree ends it" do
    results = %{"t1" => @landed, "t2" => %{"ci" => %{"verdict" => "green"}}}
    assert Workflow.current(@issue, snapshot(0, results)) == nil
  end

  test "a red ci at the newer tree sends it to fix with the failing tests" do
    red = %{"verdict" => "red", "commit" => "c2", "tree" => "t2", "failing" => ["b test"]}
    results = %{"t1" => @landed, "t2" => %{"ci" => red}}
    assert %{name: "fix", note: note} = Workflow.current(@issue, snapshot(0, results))
    assert note =~ "b test"
  end

  test "with a commit of its own since, it is certified and reviewed again" do
    assert %{name: "certify"} = Workflow.current(@issue, snapshot(1, %{"t1" => @landed}))
  end

  test "a work that never landed starts at fix" do
    assert %{name: "fix"} = Workflow.current(@issue, snapshot(0, %{}))
  end
end
