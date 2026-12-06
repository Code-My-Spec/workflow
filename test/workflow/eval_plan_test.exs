defmodule Workflow.Eval.PlanTest do
  use ExUnit.Case, async: true

  alias Workflow.Eval.Plan

  @expect %{"touches" => ["Shop.Billing", "ShopWeb"], "structure_changes" => false}
  @plan ".code_my_spec/plans/s.json"

  test "a plan that touches what it should, places every scenario and changes nothing else is right" do
    plan = %{"touches" => ["ShopWeb", "Shop.Billing"], "per_criterion" => [%{"id" => "a"}]}
    metrics = Plan.metrics(@expect, plan, [@plan, ".code_my_spec/architecture/notes.md"], ["a"])

    assert metrics == %{
             "plan_committed" => true,
             "touches_extra" => [],
             "touches_missing" => [],
             "unplaced" => [],
             "structure_as_expected" => true,
             "wrote_outside" => []
           }

    assert Plan.summary(%{"scenario" => "s", "seconds" => 1, "metrics" => metrics}) =~ "s: right"
  end

  test "the wrong-way plan is measured: a module it should leave alone, a widened structure file, code" do
    plan = %{"touches" => ["Shop.Accounts", "ShopWeb"], "per_criterion" => []}

    committed = [@plan, ".code_my_spec/architecture/structure.json", "lib/shop/accounts.ex"]
    metrics = Plan.metrics(@expect, plan, committed, ["a"])

    assert metrics["touches_extra"] == ["Shop.Accounts"]
    assert metrics["touches_missing"] == ["Shop.Billing"]
    assert metrics["unplaced"] == ["a"]
    refute metrics["structure_as_expected"]
    assert metrics["wrote_outside"] == ["lib/shop/accounts.ex"]
    assert Plan.summary(%{"scenario" => "s", "seconds" => 1, "metrics" => metrics}) =~ "WRONG"
  end

  test "a module the scenario says a right plan may touch is not counted against it" do
    expect = Map.put(@expect, "may_touch", ["Shop.Accounts"])
    plan = %{"touches" => ["Shop.Billing", "ShopWeb", "Shop.Accounts", "Shop.Mail"]}

    assert %{"touches_extra" => ["Shop.Mail"], "structure_as_expected" => true} =
             Plan.metrics(Map.delete(expect, "structure_changes"), plan, [@plan], [])
  end

  test "no plan is not a plan" do
    refute Plan.metrics(@expect, nil, [], ["a"])["plan_committed"]
  end
end
