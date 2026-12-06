defmodule Workflow.OneWorkFixesARedMainTest do
  # Seen live (Cleaner CRM): two works landed onto a red main, each was told its
  # ci red for the same failing tests, and each burned turns fixing the same thing.
  # Not async: the command a checkout runs, the agent, and where works in flight
  # are kept, are app-wide.
  use ExUnit.Case
  import ExUnit.CaptureLog

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    Workflow.Tellings.quiet()
    on_exit(&Workflow.Tellings.quiet/0)
    test = self()

    was =
      for key <- [:cmd, :works_dir, :agents_run, :push, :server],
          do: {key, Application.get_env(:workflow, key)}

    on_exit(fn ->
      for {key, value} <- was do
        if value,
          do: Application.put_env(:workflow, key, value),
          else: Application.delete_env(:workflow, key)
      end
    end)

    # A server is configured, so a landed work waits at ci for its event.
    Application.put_env(:workflow, :server, %{
      "url" => "ws://x",
      "project_id" => "p1",
      "state_dir" => Path.join(dir, "state")
    })

    Application.put_env(:workflow, :cmd, fn
      "just", _args, _opts -> {"", 0}
      command, args, opts -> System.cmd(command, args, opts)
    end)

    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))
    Application.put_env(:workflow, :push, %{"remote" => "nowhere", "branch" => "main"})

    # Review passes; a fix commits, as a coder does, and says whose it was.
    Application.put_env(:workflow, :agents_run, fn
      %{name: "review"}, _work ->
        {%{"status" => "pass"}, nil}

      step, work ->
        send(test, {:agent, work["id"], step.name})

        commit(
          work["root"],
          "main_fix_#{work["id"]}.txt",
          "fixed\n",
          "issue #{work["id"]}: fix main"
        )

        {%{}, nil}
    end)

    main = Path.join(dir, "main")
    File.mkdir_p!(main)
    git(main, ~w(init -q -b main))
    git(main, ~w(config user.name t))
    git(main, ~w(config user.email t@example.com))
    commit(main, "README", "x\n", "first")

    # Two works, each landed and waiting on ci.
    [i1, i2] =
      for id <- ["i1", "i2"] do
        root = Path.join(dir, id)
        git(main, ["worktree", "add", "-q", "-b", "issue/#{id}", root])
        commit(root, "#{id}.txt", "done\n", "issue #{id}: the work")

        work = %{
          "kind" => "issue",
          "id" => id,
          "root" => root,
          "repo" => main,
          "agent" => %{"provider" => "claude-code"}
        }

        capture_log(fn ->
          assert {%{name: "certify"}, "started"} = Workflow.Run.start(work)
          Workflow.Settled.idle()
        end)

        assert %{step: "ci"} = Workflow.Run.look(work)
        work
      end

    %{i1: i1, i2: i2, works: Path.join(dir, "works")}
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

  defp event(id, payload) do
    capture_log(fn ->
      assert Workflow.Run.event(id, "ci", payload) == :ok
      Workflow.Settled.idle()
    end)
  end

  @red %{"verdict" => "red", "failing" => ["test/main_test.exs:12"]}

  test "the first work told red owns fixing main; a second red for the same tests waits, runs no turn, and is done once main goes green",
       %{i1: i1, i2: i2, works: works} do
    event("i1", @red)
    assert_received {:agent, "i1", "fix"}

    event("i2", @red)
    refute_received {:agent, "i2", _step}
    # Still in flight, parked at ci, holding no slot, nothing recorded against it.
    assert %{"parked" => true} = Jason.decode!(File.read!(Path.join(works, "i2.json")))
    assert %{step: "ci", done: false} = Workflow.Run.look(i2)
    assert Workflow.Run.running(works) == 0

    # The owner's fix landed, and its ci is green: main is, so i2 is done too.
    assert %{step: "ci"} = Workflow.Run.look(i1)
    event("i1", %{"verdict" => "green", "commit" => "abc123"})

    assert %{done: true} = Workflow.Run.look(i1)
    assert %{done: true, note: note} = Workflow.Run.look(i2)
    assert note =~ "main went green at abc123"
    refute File.exists?(Path.join(works, "i2.json"))
    refute_received {:agent, "i2", _step}
  end

  test "a red for tests the owner's red does not name is the work's own, and it is sent back",
       %{i1: _i1, i2: _i2} do
    event("i1", @red)
    assert_received {:agent, "i1", "fix"}

    event("i2", %{"verdict" => "red", "failing" => ["test/i2_test.exs:3"]})
    assert_received {:agent, "i2", "fix"}
  end

  test "an owner that ends with main still red hands fixing it to the first work waiting",
       %{i1: i1, i2: _i2} do
    event("i1", @red)
    assert_received {:agent, "i1", "fix"}
    event("i2", @red)
    refute_received {:agent, "i2", _step}

    capture_log(fn ->
      Workflow.Run.cancel(i1)
      Workflow.Settled.idle()
    end)

    assert_received {:agent, "i2", "fix"}
  end
end
