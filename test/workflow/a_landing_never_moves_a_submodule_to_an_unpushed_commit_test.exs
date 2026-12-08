defmodule Workflow.ALandingNeverMovesASubmoduleToAnUnpushedCommitTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  defp git(cd, args) do
    {out, 0} =
      System.cmd("git", ["-c", "protocol.file.allow=always" | args],
        cd: cd,
        stderr_to_stdout: true,
        env: [
          {"GIT_AUTHOR_NAME", "t"},
          {"GIT_AUTHOR_EMAIL", "t@example.com"},
          {"GIT_COMMITTER_NAME", "t"},
          {"GIT_COMMITTER_EMAIL", "t@example.com"}
        ]
      )

    String.trim(out)
  end

  setup %{tmp_dir: dir} do
    remote = Path.join(dir, "spec.git")
    seed = Path.join(dir, "seed")
    repo = Path.join(dir, "repo")
    for path <- [seed, repo], do: File.mkdir_p!(path)

    git(dir, ["init", "-q", "--bare", "-b", "main", remote])
    git(seed, ~w(init -q -b main))
    File.write!(Path.join(seed, "a.txt"), "a\n")
    git(seed, ~w(add -A))
    git(seed, ~w(commit -q -m first))
    git(seed, ["push", "-q", remote, "main"])

    git(repo, ~w(init -q -b main))
    git(repo, ["submodule", "--quiet", "add", remote, "spec"])
    git(repo, ~w(commit -q -m submodule))
    git(repo, ~w(checkout -q -b work))

    sub = Path.join(repo, "spec")
    File.write!(Path.join(sub, "a.txt"), "changed\n")
    git(sub, ~w(commit -q -am changed))
    sha = git(sub, ~w(rev-parse HEAD))
    git(repo, ~w(commit -q -am moved))

    %{repo: repo, sub: sub, sha: sha}
  end

  test "a work that moves a submodule to a commit its remote lacks is refused, naming the commit",
       %{repo: repo, sha: sha} do
    assert %{"status" => "refused", "note" => note} =
             Workflow.Checkout.unpushed_gitlink(repo, "main", "work")

    assert note =~ "submodule `spec`"
    assert note =~ sha
    assert note =~ "Nothing was landed"
  end

  test "once that commit is on the submodule's remote the work lands", %{repo: repo, sub: sub} do
    git(sub, ~w(push -q origin HEAD:refs/heads/main))
    assert Workflow.Checkout.unpushed_gitlink(repo, "main", "work") == nil
  end

  test "a work that leaves the submodule alone lands", %{repo: repo} do
    git(repo, ~w(checkout -q main))
    git(repo, ~w(checkout -q -b other))
    File.write!(Path.join(repo, "b.txt"), "b\n")
    git(repo, ~w(add b.txt))
    git(repo, ~w(commit -q -m other))
    assert Workflow.Checkout.unpushed_gitlink(repo, "main", "other") == nil
  end
end
