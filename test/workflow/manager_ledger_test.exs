defmodule Workflow.ManagerLedgerTest do
  # Not async: the manager, its run and the works directory are the whole application's.
  use ExUnit.Case

  @moduletag :tmp_dir

  @manager %{"agent" => %{"provider" => "claude-code"}, "repo" => "/nowhere/repo"}
  @prefix Alloy.Context.Compactor.summary_prefix()

  @instruction %{
    "id" => "i1",
    "kind" => "instruction",
    "body" => "Never call list_issues.",
    "author" => "chat",
    "source" => "John",
    "written" => "2026-12-03T10:00:00Z"
  }
  @promise %{
    "id" => "p1",
    "kind" => "promise",
    "body" => "Tell swat when hosted-hostnames lands.",
    "author" => "manager",
    "source" => nil,
    "written" => "2026-12-04T10:00:00Z"
  }

  setup %{tmp_dir: dir} do
    Workflow.Tellings.quiet()
    was = for key <- [:manager, :works_dir], do: {key, Application.get_env(:workflow, key)}
    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))
    Application.put_env(:workflow, :manager, @manager)

    on_exit(fn ->
      Workflow.Tellings.quiet()
      for key <- [:manager_run, :manager_ledger], do: Application.delete_env(:workflow, key)

      for {key, value} <- was do
        if value,
          do: Application.put_env(:workflow, key, value),
          else: Application.delete_env(:workflow, key)
      end
    end)
  end

  defp ledger(rows) do
    test = self()

    Application.put_env(:workflow, :manager_ledger, fn
      "list_ledger", _args ->
        {:ok, %{"result" => %{"rows" => rows, "used" => 0, "cap" => 12_000}}}

      event, args ->
        send(test, {:ledger, event, args})

        {:ok,
         %{"result" => %{"id" => "new", "kind" => args["kind"] || "promise", "status" => "open"}}}
    end)
  end

  defp run(reply) do
    test = self()

    Application.put_env(:workflow, :manager_run, fn text, opts ->
      send(test, {:ran, text, opts})
      {:ok, %{text: "ok", messages: reply.(text, opts)}}
    end)
  end

  defp plain(text, opts),
    do: opts[:messages] ++ [Alloy.Message.user(text), Alloy.Message.assistant("ok")]

  test "the open rows are in the brief every turn, word for word" do
    ledger([@instruction, @promise])
    run(&plain/2)

    Workflow.Manager.tell("status?")

    assert_received {:ran, _text, opts}

    assert opts[:system_prompt] =~
             "[instruction] Never call list_issues. (chat, from John, 2026-12-03, id i1)"

    assert opts[:system_prompt] =~
             "[promise] Tell swat when hosted-hostnames lands. (manager, 2026-12-04, id p1)"
  end

  test "a row someone else wrote is put before the manager once, its own never" do
    ledger([@instruction, @promise])
    run(&plain/2)

    Workflow.Manager.tell("first")
    assert_received {:ran, first, _opts}
    assert first =~ "Added to your ledger since you last read it:"
    assert first =~ "Never call list_issues."
    refute first =~ "Tell swat"

    Workflow.Manager.tell("second")
    assert_received {:ran, "second", _opts}
  end

  test "the manager's summary is its own, and tells the summariser to write no rule" do
    ledger([])
    run(&plain/2)

    Workflow.Manager.tell("hello")

    assert_received {:ran, _text, opts}
    assert opts[:compaction].summary_prompt =~ "Do not write any rule"
    assert opts[:compaction].summary_prompt =~ "Do not say where any work stands"
    assert opts[:compaction].summary_prompt =~ "merge it"
    # The provider's own window setting is kept beside it.
    assert opts[:compaction].clear_tool_results == false
  end

  test "a summary a compaction wrote is kept on disk, once", %{tmp_dir: dir} do
    ledger([])
    summary = @prefix <> "\n## Situation\nMid-flight on the hosted hostnames work."

    run(fn text, _opts ->
      [Alloy.Message.user(summary), Alloy.Message.user(text), Alloy.Message.assistant("ok")]
    end)

    Workflow.Manager.tell("one")
    assert [file] = Path.wildcard(Path.join([dir, "manager-summaries", "*.md"]))
    assert File.read!(file) =~ "Mid-flight on the hosted hostnames work."

    # The same summary still in the conversation next turn is not kept twice.
    run(&plain/2)
    Workflow.Manager.tell("two")
    assert [^file] = Path.wildcard(Path.join([dir, "manager-summaries", "*.md"]))
  end

  test "its ledger tools call the server and say what happened" do
    ledger([])
    tools = Workflow.Manager.tools(@manager)
    add = Enum.find(tools, &(&1.name == "add_ledger_row"))
    close = Enum.find(tools, &(&1.name == "close_ledger_row"))

    assert {:ok, "Done: promise row new is open."} =
             add.execute.(%{"kind" => "promise", "body" => "Tell swat."}, %{})

    assert_received {:ledger, "add_ledger_row", %{"kind" => "promise", "body" => "Tell swat."}}

    Application.put_env(:workflow, :manager_ledger, fn _event, _args ->
      {:error, %{"reason" => "A standing instruction is the owner's."}}
    end)

    assert {:ok, "Not done: A standing instruction is the owner's."} =
             close.execute.(%{"id" => "i1", "reason" => "done"}, %{})
  end
end
