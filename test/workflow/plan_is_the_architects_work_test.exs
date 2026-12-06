defmodule Workflow.PlanIsTheArchitectsWorkTest do
  use ExUnit.Case, async: true

  test "a plan is a kind of work of its own: the architect plans, then certify, promote and ci" do
    assert "plan" in Workflow.Run.kinds()
    assert {Workflow.Steps, "plan"} = Workflow.Run.template("plan")

    assert [plan, certify, promote, ci] = Workflow.Workflows.steps!("plan")
    assert %{name: "plan", actor: :architect, kind: "agent", agent: agent} = plan
    # One conversation for the whole project, which writes and never decides or asks.
    assert agent.persistent == true
    refute Map.has_key?(agent, :decides)
    refute Map.has_key?(agent, :asks)
    assert agent.brief =~ ".code_my_spec/plans/"
    assert agent.brief =~ "never ask them a question"

    assert %{name: "certify", kind: "recipe", on: %{"failed" => "plan"}} = certify
    assert %{name: "promote", kind: "merge"} = promote
    assert %{name: "ci", kind: "wait"} = ci
  end

  test "the architect runs on the product manager's model where the settings name none" do
    step = hd(Workflow.Workflows.steps!("plan"))
    work = %{"root" => "/tmp", "agents" => %{"coder" => %{"provider" => "claude-code"}}}

    assert {:ok, {AlloyClaudeCode, %{model: "claude-opus-5-5"}}} =
             Workflow.Agents.provider(step, work)
  end

  test "the builders of a story and a journey are told of the plan: QA, the coder and the reviewer" do
    for kind <- ["story", "journey"],
        %{agent: %{brief: brief}, actor: actor} <- Workflow.Workflows.steps!(kind),
        actor in [:qa, :coder, :reviewer] do
      assert brief =~ ".code_my_spec/plans/<this #{kind}'s id>.json", "#{kind} #{actor}"
    end

    coder = Enum.find(Workflow.Workflows.steps!("story"), &(&1.actor == :coder))
    assert coder.agent.brief =~ "only in the modules it `touches`"
  end
end
