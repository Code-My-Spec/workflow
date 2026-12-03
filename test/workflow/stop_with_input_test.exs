defmodule Workflow.StopWithInputTest do
  use ExUnit.Case, async: true

  alias Workflow.StopWithInput

  test "stops when the input ends, not before" do
    {:ok, input} = StringIO.open("a line\nanother\n")
    test = self()
    StopWithInput.stop_when_input_ends(input, fn -> send(test, :stopped) end)
    assert_received :stopped
    assert StringIO.contents(input) == {"", ""}
  end

  # On a real pipe: the other end closing is enough, with nothing to kill the loop.
  @tag :tmp_dir
  test "a process watching its input ends when the pipe to it closes", %{tmp_dir: dir} do
    alive = Path.join(dir, "alive")
    {_, 0} = System.cmd("mkfifo", [alive])
    script = Path.join(dir, "loop.sh")

    File.write!(script, """
    #!/bin/sh
    exec elixir -pa "$1" -e 'IO.puts("up"); Workflow.StopWithInput.stop_when_input_ends(:stdio, fn -> System.halt(0) end)' 9>"$2"
    """)

    File.chmod!(script, 0o755)
    # `cat` ends when the process holding the fifo's other end has ended.
    cat =
      Port.open({:spawn_executable, System.find_executable("cat")}, [:exit_status, args: [alive]])

    loop =
      Port.open({:spawn_executable, script}, [
        :binary,
        :exit_status,
        {:line, 1024},
        args: [Mix.Project.compile_path(), alive]
      ])

    assert_receive {^loop, {:data, {:eol, "up"}}}, 30_000
    refute_receive {^cat, {:exit_status, _}}, 200
    Port.close(loop)
    assert_receive {^cat, {:exit_status, _}}, 10_000
  end
end
