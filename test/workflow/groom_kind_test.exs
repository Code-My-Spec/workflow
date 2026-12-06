defmodule Workflow.GroomKindTest do
  # Not async: the server's line is app-wide.
  use ExUnit.Case

  @template {Workflow.Steps, "groom"}

  defp snapshot(result),
    do: %{head: "t0", main: "main", commits: 0, results: %{"t0" => result}}

  test "groom is a kind of work the product manager does alone, with the backlog tool and no code tools" do
    assert "groom" in Workflow.Run.kinds()
    assert Workflow.Run.template("groom") == @template

    assert [%{name: "groom", actor: :product, agent: agent}] = Workflow.Template.steps(@template)
    assert agent.tools == [:read, :bash, :reorder_backlog]
    assert agent.decides == true
    refute agent[:persistent]
    assert Workflow.ReorderBacklog in Workflow.Agents.tools(agent)
  end

  test "a groom work is done once the product manager passes it, and goes back to it on a fail" do
    assert %{name: "groom"} = Workflow.current(@template, snapshot(%{}))
    assert Workflow.current(@template, snapshot(%{"groom" => %{"status" => "pass"}})) == nil

    failed = %{"groom" => %{"status" => "fail", "note" => "reorder_backlog stopped answering"}}
    assert %{name: "groom", note: note} = Workflow.current(@template, snapshot(failed))
    assert note =~ "reorder_backlog stopped answering"
  end

  test "reorder_backlog asks the server over the loop's line and answers with the new order" do
    test = self()

    line =
      spawn_link(fn ->
        receive do
          {:"$gen_call", from, {:push, event, payload}} ->
            send(test, {:pushed, event, payload})
            GenServer.reply(from, {:ok, %{"entries" => [%{"name" => "s1", "position" => 1}]}})
        end
      end)

    Process.register(line, Workflow.Server)

    assert {:ok, text} = Workflow.ReorderBacklog.execute(%{"order" => ["s1"]}, %{})
    assert_received {:pushed, "reorder_backlog", %{"order" => ["s1"]}}
    assert [%{"name" => "s1"}] = Jason.decode!(text)
  end
end
