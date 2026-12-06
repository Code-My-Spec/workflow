defmodule Workflow.LandedWorkIsNotAskedAgainTest do
  @moduledoc """
  Seen live (2026-12-05, `mix workflow.eval.architect`): a plan that had landed
  and waited on ci was, at a restart, not found landed, because the loop looked
  for its coder and a plan has none; the architect was asked to plan it again.
  A landed work is found by who its red ci goes back to.
  """
  use ExUnit.Case, async: true

  defp repairer(kind),
    do: kind |> Workflow.Run.template() |> Workflow.Template.steps() |> Workflow.Run.repairer()

  test "a landed plan or survey answers to its ci as an issue does: the architect repairs a red one" do
    assert %{name: "plan", actor: :architect} = repairer("plan")
    assert %{name: "survey", actor: :architect} = repairer("survey")
    assert %{actor: :coder} = repairer("issue")
    assert %{actor: :coder} = repairer("story")
  end

  test "a kind with no ci (an interview) walks on as it is" do
    assert repairer("interview") == nil
    assert repairer("specify") == nil
  end
end
