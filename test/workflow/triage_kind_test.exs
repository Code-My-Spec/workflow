defmodule Workflow.TriageKindTest do
  use ExUnit.Case, async: true

  @template {Workflow.Steps, "triage"}

  defp snapshot(result),
    do: %{head: "t0", main: "main", commits: 0, results: %{"t0" => result}}

  test "triage is a kind of work the product manager does alone, with no code tools" do
    assert "triage" in Workflow.Run.kinds()
    assert Workflow.Run.template("triage") == @template

    assert [%{name: "triage", actor: :product, agent: agent}] = Workflow.Template.steps(@template)
    assert agent.tools == [:read, :bash]
    assert agent.decides == true
    # Its own conversation: a sweep of every issue is kept out of the interviews'.
    refute agent[:persistent]
    assert agent.brief =~ "never assign or start work"
  end

  test "a triage work is on its one step until the product manager passes it, and then it is done" do
    assert %{name: "triage", actor: :product} = Workflow.current(@template, snapshot(%{}))

    assert Workflow.current(@template, snapshot(%{"triage" => %{"status" => "pass"}})) == nil
  end

  test "a triage the product manager fails goes back to it with what failed" do
    failed = %{"triage" => %{"status" => "fail", "note" => "the issues tools stopped answering"}}

    assert %{name: "triage", note: note} = Workflow.current(@template, snapshot(failed))
    assert note =~ "the issues tools stopped answering"
  end
end
