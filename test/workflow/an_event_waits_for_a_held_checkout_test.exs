defmodule Workflow.AnEventWaitsForAHeldCheckoutTest do
  # Not async: the command a checkout runs, the agent, the manager, and where
  # works in flight are kept, are app-wide.
  use ExUnit.Case
  import ExUnit.CaptureLog

  @moduletag :tmp_dir

  # Seen live: promote pushed, and the server's ci event came while the work's
  # own turn still held its checkout. The event was dropped ("ci not started: an
  # agent is already at work"), and the work sat parked at ci with its verdict
  # recorded. The event waits for the holder and runs the work on.

  # A log handler: each line the event's turns say about the held checkout comes
  # to the test, so it lets the holder go only once the event has met the lock.
  def log(%{msg: msg}, %{config: %{test: test}}) do
    text =
      case msg do
        {:string, chardata} -> IO.chardata_to_string(chardata)
        {format, args} when is_list(args) -> format |> :io_lib.format(args) |> to_string()
        _report -> ""
      end

    if text =~ "[Workflow i1] ci " and text =~ "at work in", do: send(test, {:held, text})
  end

  setup %{tmp_dir: dir} do
    Workflow.Tellings.quiet()
    on_exit(&Workflow.Tellings.quiet/0)

    test = self()

    was =
      for key <- [
            :cmd,
            :works_dir,
            :agents_run,
            :push,
            :manager,
            :manager_run,
            :recipients,
            :server
          ],
          do: {key, Application.get_env(:workflow, key)}

    # A server is configured, so a landed work waits at ci for its event; its
    # state dir holds no sign-in, so nothing is asked of it.
    Application.put_env(:workflow, :server, %{
      "url" => "ws://x",
      "project_id" => "p1",
      "state_dir" => Path.join(dir, "state")
    })

    on_exit(fn ->
      for {key, value} <- was do
        if value,
          do: Application.put_env(:workflow, key, value),
          else: Application.delete_env(:workflow, key)
      end
    end)

    # Git is real; `just` is never run, and passes.
    Application.put_env(:workflow, :cmd, fn
      "just", _args, _opts -> {"", 0}
      command, args, opts -> System.cmd(command, args, opts)
    end)

    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))
    # No such remote: promote merges into the main copy and pushes nothing.
    Application.put_env(:workflow, :push, %{"remote" => "nowhere", "branch" => "main"})

    # A fake manager: what it is told comes to the test.
    Application.delete_env(:workflow, :recipients)

    Application.put_env(:workflow, :manager, %{
      "hears_every_done" => true,
      "agent" => %{"provider" => "claude-code"},
      "repo" => "/nowhere/repo"
    })

    Application.put_env(:workflow, :manager_run, fn message, opts ->
      send(test, {:manager_told, message})
      {:ok, %{text: "noted", messages: opts[:messages]}}
    end)

    :ok = :logger.add_handler(:an_event_waits, __MODULE__, %{config: %{test: test}})
    on_exit(fn -> :logger.remove_handler(:an_event_waits) end)

    main = Path.join(dir, "main")
    File.mkdir_p!(main)
    git(main, ~w(init -q -b main))
    git(main, ~w(config user.name t))
    git(main, ~w(config user.email t@example.com))
    commit(main, "fix.txt", "broken\n", "first")

    root = Path.join(dir, "i1")
    git(main, ["worktree", "add", "-q", "-b", "issue/i1", root])
    commit(root, "fix.txt", "fixed\n", "issue i1: the fix")

    work = %{
      "kind" => "issue",
      "id" => "i1",
      "root" => root,
      "repo" => main,
      "agent" => %{"provider" => "claude-code"}
    }

    %{root: root, work: work, in_flight: Path.join([dir, "works", "i1.json"])}
  end

  defp git(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(out)
  end

  defp commit(dir, file, content, message) do
    File.write!(Path.join(dir, file), content)
    git(dir, ["add", file])
    git(dir, ["commit", "-q", "-m", message])
  end

  # Through certify, review (passed) and promote: landed, parked at ci.
  defp land(work, file) do
    Application.put_env(:workflow, :agents_run, fn
      %{name: "review"}, _work -> {%{"status" => "pass"}, nil}
      step, _work -> flunk("no #{step.name} turn was expected")
    end)

    capture_log(fn ->
      assert {%{name: "certify"}, "started"} = Workflow.Run.start(work)
      Workflow.Settled.idle()
    end)

    assert %{step: "ci", actor: :external, done: false} = Workflow.Run.look(work)
    assert File.exists?(file)
    flush()

    Application.put_env(:workflow, :agents_run, fn step, _work ->
      flunk("no #{step.name} turn was expected")
    end)
  end

  defp flush do
    receive do
      _any -> flush()
    after
      0 -> :ok
    end
  end

  # Stands in for the work's own turn: holds the checkout's lock, named as a
  # work's turns are, until the test lets it go; then it ends.
  defp hold(root) do
    test = self()

    holder =
      spawn_link(fn ->
        :global.trans({{Workflow.Run, root}, self()}, fn ->
          :yes = :global.register_name({Workflow.Run, :turns, root}, self())
          send(test, :holding)
          receive do: (:release -> :ok)
        end)
      end)

    assert_receive :holding
    holder
  end

  test "a ci event that comes while the work's own turn holds its checkout runs the work on once the turn ends",
       %{root: root, work: work, in_flight: file} do
    land(work, file)
    holder = hold(root)
    ref = Process.monitor(holder)

    capture_log(fn ->
      assert Workflow.Run.event("i1", "ci", %{"verdict" => "green"}) == :ok
      # The event has met the held lock before the holder lets it go.
      receive do: ({:held, _line} -> :ok)
      send(holder, :release)
      receive do: ({:DOWN, ^ref, :process, _pid, _reason} -> :ok)
      Workflow.Settled.idle()
    end)

    refute File.exists?(file), "the work is still parked at ci: its ci event was dropped"
    assert %{done: true} = Workflow.Run.look(work)

    assert_received {:manager_told, notice}
    assert notice =~ "issue i1: done"
  end

  test "a ci event that waited on a turn which ended the work runs nothing more",
       %{root: root, work: work, in_flight: file} do
    land(work, file)
    holder = hold(root)
    ref = Process.monitor(holder)

    capture_log(fn ->
      assert Workflow.Run.event("i1", "ci", %{"verdict" => "green"}) == :ok
      receive do: ({:held, _line} -> :ok)
      # The holder took the event and ended the work: it is no longer in flight.
      File.rm!(file)
      send(holder, :release)
      receive do: ({:DOWN, ^ref, :process, _pid, _reason} -> :ok)
      Workflow.Settled.idle()
    end)

    refute File.exists?(file), "a work that ended was put back in flight"
    refute_received {:manager_told, _notice}
  end
end
