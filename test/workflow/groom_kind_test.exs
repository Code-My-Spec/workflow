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

    assert agent.tools ==
             [
               :read,
               :bash,
               :reorder_backlog,
               :list_queue,
               :update_queue_entry,
               :delete_queue_entry,
               :pull_in
             ]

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

  test "the product manager reads, changes and removes queue entries on the server, in intake and in grooming" do
    queue = [
      Workflow.QueueTools.List,
      Workflow.QueueTools.Update,
      Workflow.QueueTools.Delete,
      Workflow.QueueTools.PullIn
    ]

    for kind <- ~w(interview groom) do
      [%{actor: :product, agent: agent} | _rest] =
        Workflow.Template.steps(Workflow.Run.template(kind))

      assert queue -- Workflow.Agents.tools(agent) == []
    end

    test = self()

    line =
      spawn_link(fn ->
        for reply <- [
              {:ok, %{"entries" => [%{"id" => "dead"}]}},
              {:ok, %{"entries" => []}},
              {:error, %{"reason" => "a loop has pulled it"}},
              {:ok, %{"entry" => %{"id" => "who", "status" => "stopped"}}},
              {:ok, %{"entry" => %{"id" => "s1", "pulled_in" => true}}}
            ] do
          receive do
            {:"$gen_call", from, {:push, event, payload}} ->
              send(test, {:pushed, event, payload})
              GenServer.reply(from, reply)
          end
        end
      end)

    Process.register(line, Workflow.Server)

    assert {:ok, listed} = Workflow.QueueTools.List.execute(%{}, %{})
    assert [%{"id" => "dead"}] = Jason.decode!(listed)
    assert_received {:pushed, "list_queue", %{}}

    assert {:ok, "[]"} = Workflow.QueueTools.Delete.execute(%{"id" => "dead"}, %{})
    assert_received {:pushed, "delete_queue_entry", %{"id" => "dead"}}

    assert {:error, refused} = Workflow.QueueTools.Delete.execute(%{"id" => "who"}, %{})
    assert refused =~ "a loop has pulled it"

    stop = %{"id" => "who", "status" => "stopped", "other" => "dropped"}
    assert {:ok, stopped} = Workflow.QueueTools.Update.execute(stop, %{})
    assert %{"status" => "stopped"} = Jason.decode!(stopped)

    assert_received {:pushed, "update_queue_entry",
                     %{"id" => "who", "status" => "stopped"} = sent}

    refute Map.has_key?(sent, "other")

    assert {:ok, pulled} =
             Workflow.QueueTools.PullIn.execute(%{"id" => "s1", "back" => false}, %{})

    assert %{"pulled_in" => true} = Jason.decode!(pulled)
    assert_received {:pushed, "pull_in", %{"id" => "s1", "back" => false}}
  end
end
