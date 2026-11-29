defmodule Workflow.AWorkCannotTakeAJourneyOffTheEnforcedListTest do
  # Not async: the push settings are the application's.
  use ExUnit.Case

  @moduletag :tmp_dir
  @enforced ".code_my_spec/journeys/ENFORCED"

  defp git!(cd, args) do
    {out, 0} = System.cmd("git", args, cd: cd, stderr_to_stdout: true)
    out
  end

  defp list!(cd, body, message) do
    File.mkdir_p!(Path.join(cd, Path.dirname(@enforced)))
    File.write!(Path.join(cd, @enforced), body)
    git!(cd, ["add", @enforced])
    git!(cd, ["commit", "-q", "-m", message])
  end

  test "a work that drops a slug from the main copy's list is refused; one that adds lands", %{
    tmp_dir: dir
  } do
    main = Path.join(dir, "main")
    File.mkdir_p!(main)

    for args <- [
          ~w(init -q -b main),
          ~w(config user.email test@example.com),
          ~w(config user.name Test)
        ],
        do: git!(main, args)

    list!(main, "one\nsigned k s\n", "initial")

    was = Application.get_env(:workflow, :push)
    Application.put_env(:workflow, :push, %{"remote" => "nowhere", "branch" => "main"})

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :push, was),
        else: Application.delete_env(:workflow, :push)
    end)

    promote = fn id, body ->
      copy = Path.join(dir, id)
      git!(main, ["worktree", "add", "-q", "-b", "story/#{id}", copy])
      list!(copy, body, "work on #{id}")
      Workflow.Checkout.promote(copy, %{main_copy: main}, id)
    end

    assert %{"status" => "refused", "note" => note} = promote.("drops", "two\nsigned k s\n")
    assert note =~ "no longer lists one"
    assert File.read!(Path.join(main, @enforced)) == "one\nsigned k s\n"

    # Deleting the list is taking every journey off it.
    behind = Path.join(dir, "behind")
    git!(main, ["worktree", "add", "-q", "-b", "story/behind", behind, "HEAD~0"])
    git!(behind, ["rm", "-q", @enforced])
    git!(behind, ["commit", "-q", "-m", "dropped"])
    assert %{"status" => "refused"} = Workflow.Checkout.promote(behind, %{main_copy: main}, "b")

    assert %{"status" => "promoted"} = promote.("adds", "one\ntwo\nsigned k s\n")
    assert File.read!(Path.join(main, @enforced)) == "one\ntwo\nsigned k s\n"
  end
end
