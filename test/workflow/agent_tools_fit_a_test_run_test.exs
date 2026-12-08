defmodule Workflow.AgentToolsFitATestRunTest do
  # Seen in the auction drill (2026-12-07): ten commands died at a 10 second
  # default, a limit given as a string was ignored, and `read` refused "55".
  # Not async: the pull list is app-wide.
  use ExUnit.Case

  @moduletag :tmp_dir

  defp ran(input) do
    test = self()

    executor = fn command, _dir ->
      send(test, {:ran, command})
      {"ok", 0}
    end

    Workflow.Bash.execute(input, %{bash_executor: executor, working_directory: "."})
  end

  test "the shell is in every agent's tools, says its limits, and takes a limit given as text" do
    assert Workflow.Bash in Workflow.Agents.tools(%{tools: [:bash, :read]})
    assert Workflow.Read in Workflow.Agents.tools(%{tools: [:bash, :read]})
    assert Workflow.Bash.description() =~ "2 minutes"
    assert Workflow.Bash.description() =~ "10 minutes"
    assert Workflow.Bash.input_schema().properties.timeout.default == 120_000
    assert Workflow.Bash.tool_timeout() > 600_000

    assert {:ok, _out} = ran(%{"command" => "true", "timeout" => "600000"})
    assert {:ok, _out} = ran(%{"command" => "true"})
    assert {:ok, _out} = ran(%{"command" => "true", "timeout" => "soon"})
  end

  test "read takes offset and limit given as text", %{tmp_dir: dir} do
    path = Path.join(dir, "f.txt")
    File.write!(path, Enum.map_join(1..5, "\n", &"line #{&1}"))
    context = %{working_directory: dir}

    assert {:ok, text} =
             Workflow.Read.execute(
               %{"file_path" => path, "offset" => "2", "limit" => "2"},
               context
             )

    assert text =~ "line 2"
    assert text =~ "line 3"
    refute text =~ "line 4"
  end

  test "gaps given as one JSON string of a list are recorded as the list" do
    {:ok, decided} = Agent.start_link(fn -> nil end)
    [tool] = Workflow.Agents.decide(%{decides: true}, decided)
    gaps = Jason.encode!(["did not run the tests", "one file read in part"])

    assert {:ok, _recorded} = tool.execute.(%{"decision" => "pass", "gaps" => gaps}, %{})

    assert %{"gaps" => ["did not run the tests", "one file read in part"]} =
             Agent.get(decided, & &1)
  end

  test "one project's pull caps are set without dropping another's" do
    was = Application.get_env(:workflow, :pulls)

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :pulls, was),
        else: Application.delete_env(:workflow, :pulls)
    end)

    Application.put_env(:workflow, :pulls, %{"theirs" => %{"build" => 1}})

    assert %{"theirs" => %{"build" => 1}, "top" => %{"build" => 2}} =
             Workflow.Run.set_pulls("top", %{"build" => 2})

    assert Workflow.Run.set_pulls("top", nil) == %{"theirs" => %{"build" => 1}}
  end
end
