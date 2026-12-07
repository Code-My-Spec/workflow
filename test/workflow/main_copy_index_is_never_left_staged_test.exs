defmodule Workflow.MainCopyIndexIsNeverLeftStagedTest do
  # Seen live (2026-12-07): eight works stopped at once, three hit git's index
  # lock, and one issue file's removal was left staged in the main copy. Every
  # merge into main then refused to start, and two builds were sent back three
  # times with nothing to change.
  use ExUnit.Case

  @moduletag :tmp_dir

  alias Workflow.Checkout

  setup %{tmp_dir: dir} do
    was = Application.get_env(:workflow, :cmd)

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :cmd, was),
        else: Application.delete_env(:workflow, :cmd)
    end)

    main = Path.join(dir, "main")
    File.mkdir_p!(Path.join(main, "issues"))
    git(main, ~w(init -q -b main))
    git(main, ~w(config user.name t))
    git(main, ~w(config user.email t@example.com))
    File.write!(Path.join(main, "issues/i1.yml"), "id: i1\n")
    File.write!(Path.join(main, "README"), "hi\n")
    git(main, ~w(add -A))
    git(main, ~w(commit -q -m first))
    %{main: main}
  end

  defp git(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(out)
  end

  # `git commit` fails `times` times with `said`, then runs as usual.
  defp failing_commit(times, said) do
    left = :counters.new(1, [])
    :counters.put(left, 1, times)

    Application.put_env(:workflow, :cmd, fn
      "git", ["commit" | _] = args, opts ->
        if :counters.get(left, 1) > 0 do
          :counters.sub(left, 1, 1)
          {said, 128}
        else
          System.cmd("git", args, opts)
        end

      command, args, opts ->
        System.cmd(command, args, opts)
    end)
  end

  test "a removal that hits git's index lock is tried again and committed", %{main: main} do
    failing_commit(2, "fatal: Unable to create '.git/index.lock': File exists.")

    assert Checkout.remove_files(main, ["issues/i1.yml"], "issue i1: stopped") == :ok
    refute File.exists?(Path.join(main, "issues/i1.yml"))
    assert git(main, ~w(status --porcelain)) == ""
    assert git(main, ~w(log -1 --format=%s)) == "issue i1: stopped"
  end

  test "a removal that cannot be committed is undone, nothing left staged", %{main: main} do
    failing_commit(100, "fatal: no")

    assert {:error, "fatal: no"} = Checkout.remove_files(main, ["issues/i1.yml"], "x")
    assert File.exists?(Path.join(main, "issues/i1.yml"))
    assert git(main, ~w(status --porcelain)) == ""
  end

  test "a removal left staged before is committed by the next one", %{main: main} do
    git(main, ~w(rm -q issues/i1.yml))
    assert git(main, ~w(status --porcelain)) == "D  issues/i1.yml"

    assert Checkout.remove_files(main, ["issues/i1.yml"], "issue i1: stopped") == :ok
    assert git(main, ~w(status --porcelain)) == ""
  end

  test "a merge into a main copy with changes staged is stopped, saying so, not sent back",
       %{main: main} do
    root = main <> "-i2"
    git(main, ["worktree", "add", "-q", "-b", "issue/i2", root])
    File.write!(Path.join(root, "fix.txt"), "fixed\n")
    git(root, ~w(add -A))
    git(root, ~w(commit -q -m fix))
    git(main, ~w(rm -q issues/i1.yml))

    Application.put_env(:workflow, :push, %{"remote" => "nowhere", "branch" => "main"})
    on_exit(fn -> Application.delete_env(:workflow, :push) end)

    assert %{"status" => "conflicted", "note" => note} =
             Checkout.promote(root, Checkout.snapshot(root, "i2"), "i2")

    assert note =~ "blocked on the main copy"
    assert note =~ "issues/i1.yml"
    refute File.exists?(Path.join(main, "fix.txt"))
  end
end
