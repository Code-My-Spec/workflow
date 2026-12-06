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

  test "a work that changes a story or journey file is refused, its own included; the product manager's lands",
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

    assert %{"status" => "refused", "note" => note} =
             promote.("s1", ".code_my_spec/stories/other.yml", false)

    assert note =~ ".code_my_spec/stories/other.yml"
    assert File.read!(Path.join(main, ".code_my_spec/stories/other.yml")) == "title: Other\n"

    assert %{"status" => "refused"} = promote.("s2", ".code_my_spec/journeys/j.yml", false)
    # Its own file too: the loop writes none, so a change to it is an agent's.
    assert %{"status" => "refused"} = promote.("s3", ".code_my_spec/stories/s3.yml", false)
    assert %{"status" => "refused"} = promote.("s4", "proj/stories/s4.yml", false)

    # Code lands, and so does the product manager's own work on a story file.
    assert %{"status" => "promoted"} = promote.("s5", "lib/thing.ex", false)
    assert %{"status" => "promoted"} = promote.("spec-s6", ".code_my_spec/stories/s6.yml", true)
  end
end
