defmodule Workflow.ManagerHandlesExceptionsTest do
  # Not async: the manager, its run and the works directory are the whole application's.
  use ExUnit.Case
  import ExUnit.CaptureLog

  alias Workflow.Checkout
  alias Workflow.Manager.Guard

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    Workflow.Tellings.quiet()
    on_exit(&Workflow.Tellings.quiet/0)

    repo = Path.join(dir, "repo")
    File.mkdir_p!(repo)
    File.write!(Path.join(repo, "fix.txt"), "broken\n")
    File.write!(Path.join(repo, "justfile"), "copy-setup:\n\ncopy-teardown:\n")

    for args <- [
          ~w(init -q -b main),
          ~w(config user.email test@example.com),
          ~w(config user.name Test),
          ~w(add -A),
          ~w(commit -q -m initial)
        ],
        do: git(repo, args)

    keys = [:manager, :works_dir, :agents_run, :manager_run, :cmd]
    was = for key <- keys, do: {key, Application.get_env(:workflow, key)}
    test = self()

    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))

    Application.put_env(:workflow, :manager, %{
      "agent" => %{"provider" => "claude-code"},
      "repo" => repo,
      "agents" => %{
        "coder" => %{"provider" => "claude-code"},
        "reviewer" => %{"provider" => "claude-code"}
      }
    })

    # Git is real; the project's recipes pass without being run.
    Application.put_env(:workflow, :cmd, fn
      "just", _args, _opts -> {"", 0}
      command, args, opts -> System.cmd(command, args, opts)
    end)

    # What the loop tells the manager is told to the test.
    Application.put_env(:workflow, :manager_run, fn message, opts ->
      send(test, {:manager_told, message})
      {:ok, %{text: "", messages: opts[:messages]}}
    end)

    Application.put_env(:workflow, :agents_run, fn step, work ->
      send(test, {:agent, step.name, work["id"]})
      receive do: (:never -> {%{}, nil})
    end)

    on_exit(fn ->
      for {key, value} <- was do
        if value,
          do: Application.put_env(:workflow, key, value),
          else: Application.delete_env(:workflow, key)
      end
    end)

    tools = Map.new(Workflow.Manager.own_tools(Workflow.Manager.configured()), &{&1.name, &1})
    %{repo: repo, tools: tools, works: Path.join(dir, "works")}
  end

  defp git(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(out)
  end

  defp call(tools, name, input) do
    assert {:ok, said} = tools[name].execute.(input, %{})
    said
  end

  # Waits until the work is no longer kept in flight.
  defp landed(file, tries \\ 500) do
    cond do
      not File.exists?(file) -> :ok
      tries == 0 -> flunk("#{file} still in flight")
      true -> Process.sleep(10) && landed(file, tries - 1)
    end
  end

  defp end_turn(root, file) do
    with pid when is_pid(pid) <- :global.whereis_name({Workflow.Run, :turns, root}),
         do: Process.exit(pid, :kill)

    landed(file)
  end

  test "its own turns have no hand_in and no decide, and the door still has both", %{tools: own} do
    refute own["hand_in"]
    refute own["decide"]

    door = Enum.map(Workflow.Manager.tools(Workflow.Manager.configured()), & &1.name)
    assert "hand_in" in door and "decide" in door
    refute "bash" in door
  end

  test "a running work is paused without the manager being told, written in its copy, and resumed where it was",
       %{repo: repo, tools: tools, works: works} do
    root = Checkout.root(repo, "i1")
    file = Path.join(works, "i1.json")

    capture_log(fn ->
      said = call(tools, "file_issue", %{"id" => "i1", "text" => "fix.txt says broken."})
      assert said =~ "i1"
      assert_receive {:agent, "fix", "i1"}, 10_000

      # Running: what is said reaches it.
      assert call(tools, "tell", %{"id" => "i1", "say" => "mind the helper"}) == "i1: told."

      assert call(tools, "pause", %{"id" => "i1", "kind" => "issue"}) =~ "i1: paused at fix."
      refute File.exists?(file)
      assert %{"reason" => "paused by the manager"} = Checkout.stopped(root, "i1")
      refute_receive {:manager_told, _stop}, 300

      # Paused twice: nothing is running to pause.
      assert call(tools, "pause", %{"id" => "i1", "kind" => "issue"}) =~ "nothing to pause"

      # Its copy is the manager's to write and commit in; the main copy never is.
      assert call(tools, "write", %{
               "file_path" => "fix.txt",
               "content" => "fixed\n",
               "work" => "i1"
             })

      assert File.read!(Path.join(root, "fix.txt")) == "fixed\n"

      assert call(tools, "write", %{"file_path" => "fix.txt", "content" => "no\n"}) =~
               "is in the main copy"

      assert call(tools, "edit", %{
               "file_path" => Path.join(repo, "fix.txt"),
               "old_string" => "broken",
               "new_string" => "no",
               "work" => "i1"
             }) =~ "is in the main copy"

      assert File.read!(Path.join(repo, "fix.txt")) == "broken\n"
      assert call(tools, "read", %{"file_path" => "fix.txt"}) =~ "broken"

      assert call(tools, "bash", %{"command" => "git commit -qam fixed", "work" => "i1"}) != ""
      assert git(root, ~w(log -1 --format=%s)) == "fixed"
      assert call(tools, "bash", %{"command" => "git commit -qam x"}) =~ "change the main copy"

      assert call(tools, "bash", %{"command" => "git push origin HEAD", "work" => "i1"}) =~
               "never push"

      # The main copy is read freely, and is still clean.
      assert call(tools, "bash", %{"command" => "git status --short"}) == "\nexit code: 0"

      said = call(tools, "resume", %{"id" => "i1", "kind" => "issue", "say" => "I fixed it."})
      assert said =~ "i1"
      # Its fix is committed, so it goes on to its review; its checks ran on the way.
      assert_receive {:agent, "review", "i1"}, 10_000
      assert Checkout.stopped(root, "i1") == nil

      assert call(tools, "resume", %{"id" => "i1", "kind" => "issue"}) =~ "already running"
      end_turn(root, file)
    end)
  end

  test "a task of the manager's own is held with no coder on it, and is reviewed once the manager commits and resumes it",
       %{repo: repo, tools: tools, works: works} do
    root = Checkout.root(repo, "t1")

    capture_log(fn ->
      call(tools, "start_task", %{"id" => "t1", "text" => "Say fixed in fix.txt.", "mine" => true})

      assert_receive {:manager_told, told}, 10_000
      assert told =~ "task t1: its copy is made at #{root}"
      assert told =~ "held for the manager to write"
      refute_received {:agent, _step, "t1"}
      landed(Path.join(works, "t1.json"))

      call(tools, "write", %{"file_path" => "fix.txt", "content" => "fixed\n", "work" => "t1"})
      call(tools, "bash", %{"command" => "git commit -qam fixed", "work" => "t1"})

      call(tools, "resume", %{"id" => "t1", "kind" => "task"})
      assert_receive {:agent, "review", "t1"}, 10_000
      refute_received {:agent, "work", "t1"}
      end_turn(root, Path.join(works, "t1.json"))
    end)
  end

  test "a task with a coder goes to its coder", %{repo: repo, tools: tools, works: works} do
    capture_log(fn ->
      call(tools, "start_task", %{"id" => "t2", "text" => "Say fixed in fix.txt."})
      assert_receive {:agent, "work", "t2"}, 10_000
      end_turn(Checkout.root(repo, "t2"), Path.join(works, "t2.json"))
    end)
  end

  test "tap_out says what became of each of its three parts, and never that support was asked when it was not",
       %{tools: tools} do
    said =
      call(tools, "tap_out", %{
        "owner" => "The sign-in change is stuck. I have asked CodeMySpec for help.",
        "support" => "promote refused: non-fast-forward. Tried a rebase twice."
      })

    assert said =~ "No work was named"
    assert said =~ "The owner: Not delivered"
    assert said =~ "Support was NOT asked"
  end

  test "a work that stopped by itself is resumed three times in an hour, and the fourth is refused for tap_out",
       %{repo: repo, tools: tools, works: works} do
    root = Checkout.root(repo, "i2")
    file = Path.join(works, "i2.json")

    capture_log(fn ->
      call(tools, "file_issue", %{"id" => "i2", "text" => "fix.txt says broken."})
      assert_receive {:agent, "fix", "i2"}, 10_000

      for _again <- 1..3 do
        # Its turn goes down: the loop stops it and tells the manager.
        end_turn(root, file)
        assert_receive {:manager_told, "issue i2: stopped at fix" <> _why}, 10_000
        assert call(tools, "resume", %{"id" => "i2", "kind" => "issue"}) =~ "i2: on fix"
        assert_receive {:agent, "fix", "i2"}, 10_000
      end

      end_turn(root, file)
      assert_receive {:manager_told, "issue i2: stopped at fix" <> _why}, 10_000

      refused = call(tools, "resume", %{"id" => "i2", "kind" => "issue"})
      assert refused =~ "was resumed 3 times in the last hour"
      assert refused =~ "call tap_out"
      refute_receive {:agent, "fix", "i2"}, 300
    end)
  end

  test "a request for who the product is for is passed on as the personas work", %{tools: tools} do
    capture_log(fn ->
      said =
        call(tools, "forward_request", %{
          "id" => "who",
          "text" => "Busy parents.",
          "kind" => "personas"
        })

      assert said =~ "who"
      assert_receive {:agent, _step, "who"}, 10_000
    end)
  end

  test "resume refuses a work that was never started, and says so", %{tools: tools} do
    said = call(tools, "resume", %{"id" => "nope", "kind" => "issue"})
    assert said =~ "It was never started."
    assert said =~ "Nothing was resumed."
  end

  test "the guard refuses deploys, releases, pushes and branch deletions anywhere, and git changes in the main copy" do
    for command <- [
          "kamal deploy -d prod",
          "fly deploy",
          "gh workflow run cms-deploy.yml -f environment=prod",
          "gh release create v1",
          "git tag v3.0.0",
          "./scripts/prod_release.sh"
        ],
        place <- [:main, :copy] do
      assert Guard.bash(command, place) =~ "deploying and releasing are never yours"
    end

    for command <- ["git push", "git push --force origin main", "git -C /x push origin :old"] do
      assert Guard.bash(command, :copy) =~ "you never push"
    end

    assert Guard.bash("git branch -D issue/i1", :copy) =~ "never delete a branch"
    assert Guard.bash("git worktree remove ../repo-i1", :main) =~ "never delete a branch"

    for command <- [
          "git commit -am x",
          "git reset --hard HEAD~1",
          "git checkout -- lib",
          "git stash"
        ] do
      assert Guard.bash(command, :main) =~ "change the main copy"
      assert Guard.bash(command, :copy) == nil
    end

    for command <- ["git status", "git log -5", "git diff main...HEAD", "mix test", "gh run list"],
        place <- [:main, :copy] do
      assert Guard.bash(command, place) == nil
    end
  end
end
