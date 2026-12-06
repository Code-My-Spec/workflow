defmodule Workflow.AWorkAlreadyOnMainIsDoneNotSentBackTest do
  # Seen live (Cleaner CRM): three works were sent back by review eight times each,
  # then parked waiting on their owner, though other works had landed the same
  # features on main and their branches carried nothing new.
  # Not async: the command a checkout runs, the agent, the manager, and where works
  # in flight are kept, are app-wide.
  use ExUnit.Case
  import ExUnit.CaptureLog

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    Workflow.Tellings.quiet()
    on_exit(&Workflow.Tellings.quiet/0)
    test = self()

    was =
      for key <- [:cmd, :works_dir, :agents_run, :push, :manager, :manager_run, :recipients],
          do: {key, Application.get_env(:workflow, key)}

    on_exit(fn ->
      for {key, value} <- was do
        if value,
          do: Application.put_env(:workflow, key, value),
          else: Application.delete_env(:workflow, key)
      end
    end)

    # Git is real; `just` is never run, only told to the test, and passes.
    Application.put_env(:workflow, :cmd, fn
      "just", args, _opts ->
        send(test, {:just, args})
        {"", 0}

      command, args, opts ->
        System.cmd(command, args, opts)
    end)

    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))
    Application.put_env(:workflow, :push, %{"remote" => "nowhere", "branch" => "main"})
    Application.delete_env(:workflow, :recipients)

    Application.put_env(:workflow, :manager, %{
      "agent" => %{"provider" => "claude-code"},
      "repo" => "/nowhere/repo"
    })

    Application.put_env(:workflow, :manager_run, fn message, opts ->
      send(test, {:manager_told, message})
      {:ok, %{text: "noted", messages: opts[:messages]}}
    end)

    main = Path.join(dir, "main")
    File.mkdir_p!(main)
    git(main, ~w(init -q -b main))
    git(main, ~w(config user.name t))
    git(main, ~w(config user.email t@example.com))
    commit(main, "fix.txt", "broken\n", "first")

    root = Path.join(dir, "i1")
    git(main, ["worktree", "add", "-q", "-b", "issue/i1", root])

    work = %{
      "kind" => "issue",
      "id" => "i1",
      "root" => root,
      "repo" => main,
      "agent" => %{"provider" => "claude-code"}
    }

    %{main: main, root: root, work: work, in_flight: Path.join([dir, "works", "i1.json"])}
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

  # The branch made the fix, and another work landed the same fix on main.
  defp landed_elsewhere(main, root) do
    commit(root, "fix.txt", "fixed\n", "issue i1: the fix")
    commit(main, "fix.txt", "fixed\n", "issue i2: the same fix")
    git(main, ~w(rev-parse --short HEAD))
  end

  defp agents(fun), do: Application.put_env(:workflow, :agents_run, fun)

  test "a work review fails, whose branch carries nothing main lacks, is done, never sent back, and the manager is told what landed it",
       %{main: main, root: root, work: work, in_flight: file} do
    commit(root, "fix.txt", "fixed\n", "issue i1: the fix")
    test = self()

    # While it is in review, another work lands the same fix on main.
    agents(fn step, _work ->
      send(test, {:agent, step.name})

      case step.name do
        "review" ->
          commit(main, "fix.txt", "fixed\n", "issue i2: the same fix")
          {%{"status" => "fail", "note" => "nothing new against main"}, nil}

        _other ->
          {%{}, nil}
      end
    end)

    log =
      capture_log(fn ->
        assert {%{name: "certify"}, "started"} = Workflow.Run.start(work)
        Workflow.Settled.idle()
      end)

    main_sha = git(main, ~w(rev-parse --short HEAD))
    assert_received {:agent, "review"}
    refute_received {:agent, "fix"}
    refute File.exists?(file)
    assert Workflow.Run.stopped(work) == nil
    assert log =~ "already on main"

    assert_received {:manager_told, notice}
    assert notice =~ "issue i1: done: already on main (#{main_sha})"
    assert notice =~ "issue i2: the same fix"
  end

  test "a work handed in again whose branch is on main already is done before its first step runs",
       %{main: main, root: root, work: work, in_flight: file} do
    main_sha = landed_elsewhere(main, root)

    agents(fn step, _work -> flunk("no #{step.name} turn was expected") end)

    capture_log(fn ->
      assert {nil, nil} = Workflow.Run.start(work)
      Workflow.Settled.idle()
    end)

    refute_received {:just, _args}
    refute File.exists?(file)
    assert_received {:manager_told, notice}
    assert notice =~ "already on main (#{main_sha})"
    assert notice =~ "issue i2: the same fix"
  end

  test "a branch with nothing done yet, or with work main lacks, is not taken for landed",
       %{main: main, root: root, work: work} do
    test = self()

    agents(fn step, _work ->
      send(test, {:agent, step.name})
      {%{}, nil}
    end)

    # Nothing done yet: the coder's.
    capture_log(fn ->
      Workflow.Run.start(work)
      Workflow.Settled.idle()
    end)

    assert_received {:agent, "fix"}
    refute_received {:manager_told, "issue i1: done: already on main" <> _}

    # Its own fix, main having moved on elsewhere: still its to land.
    commit(root, "fix.txt", "fixed\n", "issue i1: the fix")
    commit(main, "other.txt", "x\n", "issue i2: something else")
    assert Workflow.Checkout.on_main(root, "main") == nil
  end

  test "a work whose coder committed a change and reverted it is not taken for landed by what main took meanwhile",
       %{main: main, root: root, work: work} do
    commit(root, "fix.txt", "a wrong fix\n", "issue i1: a fix")
    test = self()

    # Review fails it; the coder reverts its change, and main takes another work's
    # change to the same file. The branch now comes to nothing.
    agents(fn step, _work ->
      send(test, {:agent, step.name})

      case step.name do
        "review" ->
          {%{"status" => "fail", "note" => "this does not fix it"}, nil}

        "fix" ->
          if git(root, ~w(log --oneline main..HEAD)) =~ "revert" do
            {%{}, nil}
          else
            commit(root, "fix.txt", "broken\n", "issue i1: revert the fix")
            commit(main, "fix.txt", "broken\nand more\n", "issue i2: something else")
            {%{}, nil}
          end
      end
    end)

    assert Workflow.Checkout.on_main(root, "main") == nil

    capture_log(fn ->
      Workflow.Run.start(work)
      Workflow.Settled.idle()
    end)

    assert Workflow.Checkout.on_main(root, "main") == nil
    refute_received {:manager_told, "issue i1: done: already on main" <> _}

    assert %{"reason" => "waiting on its owner: sent back 3 times with nothing changed" <> _} =
             Workflow.Run.stopped(work)
  end
end
