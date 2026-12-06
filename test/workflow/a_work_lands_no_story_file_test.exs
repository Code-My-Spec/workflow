defmodule Workflow.AWorkLandsNoStoryFileTest do
  # Not async: the push settings are the application's.
  use ExUnit.Case

  @moduletag :tmp_dir

  defp git!(cd, args) do
    {out, 0} = System.cmd("git", args, cd: cd, stderr_to_stdout: true)
    out
  end

  defp file!(cd, path, body, message) do
    File.mkdir_p!(Path.join(cd, Path.dirname(path)))
    File.write!(Path.join(cd, path), body)
    git!(cd, ["add", path])
    git!(cd, ["commit", "-q", "-m", message])
  end

  test "a work's merge keeps story and journey files as the main copy has them; the product manager's lands",
       %{tmp_dir: dir} do
    main = Path.join(dir, "main")
    File.mkdir_p!(main)

    for args <- [
          ~w(init -q -b main),
          ~w(config user.email test@example.com),
          ~w(config user.name Test)
        ],
        do: git!(main, args)

    file!(main, ".code_my_spec/stories/other.yml", "title: Other\n", "initial")

    was = Application.get_env(:workflow, :push)
    Application.put_env(:workflow, :push, %{"remote" => "nowhere", "branch" => "main"})

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :push, was),
        else: Application.delete_env(:workflow, :push)
    end)

    promote = fn id, path, product ->
      copy = Path.join(dir, id)
      git!(main, ["worktree", "add", "-q", "-b", "story/#{id}", copy])
      file!(copy, path, "title: Changed\n", "work on #{id}")
      Workflow.Checkout.promote(copy, %{main_copy: main}, id, [], product)
    end

    story = Path.join(main, ".code_my_spec/stories/other.yml")

    # A file the main copy has is kept as it is, and the work still lands.
    assert %{"status" => "promoted"} = promote.("s1", ".code_my_spec/stories/other.yml", false)
    assert File.read!(story) == "title: Other\n"

    # One it has not, the work's own included, does not arrive.
    assert %{"status" => "promoted"} = promote.("s2", ".code_my_spec/journeys/j.yml", false)
    assert %{"status" => "promoted"} = promote.("s3", ".code_my_spec/stories/s3.yml", false)
    assert %{"status" => "promoted"} = promote.("s4", "proj/stories/s4.yml", false)
    refute File.exists?(Path.join(main, ".code_my_spec/journeys/j.yml"))
    refute File.exists?(Path.join(main, ".code_my_spec/stories/s3.yml"))
    refute File.exists?(Path.join(main, "proj/stories/s4.yml"))

    # Code beside a story change lands; the story change does not.
    copy = Path.join(dir, "s5")
    git!(main, ["worktree", "add", "-q", "-b", "story/s5", copy])
    file!(copy, "lib/thing.ex", "defmodule Thing do\nend\n", "code")
    file!(copy, ".code_my_spec/stories/other.yml", "title: A draft\n", "the story as handed in")
    assert %{"status" => "promoted"} = Workflow.Checkout.promote(copy, %{main_copy: main}, "s5")
    assert File.exists?(Path.join(main, "lib/thing.ex"))
    assert File.read!(story) == "title: Other\n"
    assert git!(main, ~w(status --porcelain)) == ""
    assert git!(main, ~w(log -1 --format=%p)) |> String.split() |> length() == 2

    # A story the work wrote over and the main copy has since changed (the one seen
    # live) is no conflict: the main copy's stands.
    copy = Path.join(dir, "s7")
    git!(main, ["worktree", "add", "-q", "-b", "story/s7", copy])
    file!(copy, ".code_my_spec/stories/other.yml", "title: A draft\n", "the story as handed in")
    file!(copy, "lib/more.ex", "defmodule More do\nend\n", "code")
    file!(main, ".code_my_spec/stories/other.yml", "title: Specified\n", "specified")
    assert %{"status" => "promoted"} = Workflow.Checkout.promote(copy, %{main_copy: main}, "s7")
    assert File.read!(story) == "title: Specified\n"
    assert File.exists?(Path.join(main, "lib/more.ex"))
    assert git!(main, ~w(status --porcelain)) == ""

    # A conflict in code is still a refusal, and leaves the main copy clean.
    copy = Path.join(dir, "s8")
    git!(main, ["worktree", "add", "-q", "-b", "story/s8", copy])
    file!(copy, "lib/more.ex", "defmodule More do\n  def a, do: 1\nend\n", "code a")
    file!(copy, ".code_my_spec/stories/other.yml", "title: A draft\n", "the story as handed in")
    file!(main, "lib/more.ex", "defmodule More do\n  def b, do: 2\nend\n", "code b")
    assert %{"status" => "refused"} = Workflow.Checkout.promote(copy, %{main_copy: main}, "s8")
    assert git!(main, ~w(status --porcelain)) == ""
    assert File.read!(story) == "title: Specified\n"

    # The product manager's own work on a story file lands as written.
    assert %{"status" => "promoted"} =
             promote.("spec-s6", ".code_my_spec/stories/other.yml", true)

    assert File.read!(story) == "title: Changed\n"
  end
end
