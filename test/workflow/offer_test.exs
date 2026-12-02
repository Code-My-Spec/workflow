defmodule Workflow.OfferTest do
  # Not async: the remote a push goes to is app-wide.
  use ExUnit.Case

  @moduletag :tmp_dir

  test "a work's branch is pushed for its owner to look at, at its commit", %{tmp_dir: dir} do
    git = fn where, args ->
      {out, 0} = System.cmd("git", args, cd: where, stderr_to_stdout: true)
      String.trim(out)
    end

    remote = Path.join(dir, "remote.git")
    work = Path.join(dir, "work")
    File.mkdir_p!(work)
    git.(dir, ["init", "-q", "--bare", remote])
    git.(work, ~w(init -q -b page-design/p1))
    git.(work, ~w(config user.name t))
    git.(work, ~w(config user.email t@example.com))
    git.(work, ~w(commit -q --allow-empty -m pass))
    git.(work, ["remote", "add", "up", remote])

    was = Application.get_env(:workflow, :push)
    Application.put_env(:workflow, :push, %{"remote" => "up"})

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :push, was),
        else: Application.delete_env(:workflow, :push)
    end)

    assert Workflow.Checkout.offer(work, "p1") == :ok

    assert git.(remote, ~w(rev-parse refs/heads/page-design/p1)) ==
             git.(work, ~w(rev-parse HEAD))
  end

  test "a failed check's note is text even when its output is not" do
    assert Jason.encode!(Workflow.Checkout.note(<<"ok ", 0xB7, " end">>)) =~ "end"
  end
end
