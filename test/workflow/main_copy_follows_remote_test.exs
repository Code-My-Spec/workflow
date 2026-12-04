defmodule Workflow.MainCopyFollowsRemoteTest do
  use ExUnit.Case

  @moduletag :tmp_dir

  alias Workflow.Checkout

  # The loop's background work is waited on (`idle/0`): none is left from a test before.
  setup do
    Workflow.Tellings.quiet()
    on_exit(&Workflow.Tellings.quiet/0)
  end

  defp git(cwd, args) do
    {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
    String.trim(out)
  end

  defp identify(dir) do
    git(dir, ["config", "user.name", "t"])
    git(dir, ["config", "user.email", "t@example.com"])
  end

  # A main copy pushing to a local bare remote's dev, a work cut from it, and
  # another writer's clone of the remote.
  defp setup_repos(dir) do
    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    other = Path.join(dir, "other")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git(dir, ["init", "--bare", remote])
    git(main, ["init", "-b", "main"])
    identify(main)
    git(main, ["remote", "add", "origin", remote])
    File.write!(Path.join(main, "f.txt"), "one\n")
    git(main, ["add", "f.txt"])
    git(main, ["commit", "-m", "first"])
    git(main, ["push", "origin", "HEAD:dev"])
    git(dir, ["clone", "-b", "dev", remote, other])
    identify(other)
    git(main, ["worktree", "add", "-b", "issue/w1", work])

    %{remote: remote, main: main, other: other, work: work}
  end

  defp commit(dir, file, content, message) do
    File.write!(Path.join(dir, file), content)
    git(dir, ["add", file])
    git(dir, ["commit", "-m", message])
    git(dir, ["rev-parse", "HEAD"])
  end

  test "main-copy-follows-remote: criteria 1 and 2 - the remote gained a commit while the work ran: it lands and its push is accepted",
       %{tmp_dir: dir} do
    %{remote: remote, main: main, other: other, work: work} = setup_repos(dir)

    theirs = commit(other, "theirs.txt", "theirs\n", "another writer")
    git(other, ["push", "origin", "HEAD:dev"])
    ours = commit(work, "ours.txt", "ours\n", "the work")

    promoted = Checkout.promote(work, %{main_copy: main})

    assert %{"status" => "promoted"} = promoted
    refute Map.has_key?(promoted, "note")
    assert git(remote, ["rev-parse", "dev"]) == git(main, ["rev-parse", "HEAD"])
    assert git(remote, ["merge-base", "--is-ancestor", theirs, "dev"]) == ""
    assert git(remote, ["merge-base", "--is-ancestor", ours, "dev"]) == ""
  end

  test "main-copy-follows-remote: criterion 3 - the remote's new commit conflicts with the work: it goes back to its agent to merge, nothing is pushed",
       %{tmp_dir: dir} do
    %{remote: remote, main: main, other: other, work: work} = setup_repos(dir)

    theirs = commit(other, "f.txt", "theirs\n", "another writer")
    git(other, ["push", "origin", "HEAD:dev"])
    commit(work, "f.txt", "ours\n", "the work")

    result = Checkout.promote(work, %{main_copy: main})

    assert %{"status" => "refused", "note" => note} = result
    assert note =~ "CONFLICT"
    assert note =~ "Merge the main copy's branch into yours"
    assert git(remote, ["rev-parse", "dev"]) == theirs
    assert git(main, ["status", "--porcelain"]) == ""
    # The main copy has the remote's commit, so the work's branch can merge it.
    assert git(main, ["rev-parse", "HEAD"]) == theirs

    snapshot = %{head: "h", main: "main", results: %{"h" => %{"promote" => result}}}

    assert {:to, "fix", needs} =
             Workflow.Steps.status(
               %{
                 kind: "merge",
                 name: "promote",
                 on: %{"refused" => "fix", "conflicted" => "fix"}
               },
               snapshot
             )

    refute needs[:stop]
    assert needs.note == note
  end

  test "main-copy-follows-remote: criterion 3 - a main copy whose own commits conflict with the remote's stops, nothing pushed",
       %{tmp_dir: dir} do
    %{remote: remote, main: main, other: other, work: work} = setup_repos(dir)

    theirs = commit(other, "f.txt", "theirs\n", "another writer")
    git(other, ["push", "origin", "HEAD:dev"])
    commit(main, "f.txt", "main's\n", "the main copy's own")
    mains = git(main, ["rev-parse", "HEAD"])
    commit(work, "w.txt", "w\n", "the work")

    assert %{"status" => "conflicted", "note" => note} =
             Checkout.promote(work, %{main_copy: main})

    assert note =~ "CONFLICT"
    assert git(main, ["rev-parse", "HEAD"]) == mains
    assert git(remote, ["rev-parse", "dev"]) == theirs
  end
end
