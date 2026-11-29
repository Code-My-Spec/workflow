defmodule Workflow.ACopyIsCutFromTheRemotesNewestTest do
  # Not async: the push setting is the whole application's.
  use ExUnit.Case

  @moduletag :tmp_dir

  defp git(dir, args) do
    {out, 0} =
      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t" | args],
        cd: dir,
        stderr_to_stdout: true
      )

    out
  end

  test "a commit pushed to the remote since the main copy last followed it is in a new copy",
       %{tmp_dir: dir} do
    was = Application.get_env(:workflow, :push)
    Application.put_env(:workflow, :push, %{"remote" => "origin", "branch" => "main"})
    on_exit(fn -> Application.put_env(:workflow, :push, was) end)

    origin = Path.join(dir, "origin.git")
    repo = Path.join(dir, "repo")
    other = Path.join(dir, "other")
    File.mkdir_p!(origin)
    git(origin, ~w(init -q --bare -b main))
    git(dir, ["clone", "-q", origin, repo])
    File.write!(Path.join(repo, "justfile"), "copy-setup:\n\ncopy-teardown:\n")
    git(repo, ~w(add -A))
    git(repo, ~w(commit -q -m initial))
    git(repo, ~w(push -q origin HEAD:main))

    git(dir, ["clone", "-q", origin, other])
    File.write!(Path.join(other, "fix"), "the fix\n")
    git(other, ~w(add -A))
    git(other, ~w(commit -q -m fix))
    git(other, ~w(push -q origin HEAD:main))

    root = Workflow.Checkout.own(repo, "issue", "i1", nil)
    assert File.read!(Path.join(root, "fix")) == "the fix\n"
  end
end
