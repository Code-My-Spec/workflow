defmodule Workflow.StoryFilesTest do
  # Not async: the command a checkout runs is swapped for the whole application.
  use ExUnit.Case

  @moduletag :tmp_dir

  defp git!(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(out)
  end

  # A real repository on `main` with one commit, and a branch cut from it for the work.
  defp repo!(dir) do
    git!(dir, ~w(init -b main))
    git!(dir, ~w(config user.email test@example.com))
    git!(dir, ~w(config user.name Test))
    File.mkdir_p!(Path.join(dir, "proj"))
    File.write!(Path.join([dir, "proj", "README.md"]), "hello\n")
    git!(dir, ~w(add -A))
    git!(dir, ~w(commit -m initial))
    git!(dir, ~w(checkout -b story/s1))
  end

  defp commits(dir),
    do: git!(dir, ~w(log --format=%H main..HEAD)) |> String.split("\n", trim: true)

  test "story-files: criterion 3 - handing in an issue writes no file and makes no commit for it",
       %{tmp_dir: dir} do
    repo!(dir)

    Workflow.Run.step(%{
      "kind" => "issue",
      "id" => "i1",
      "root" => dir,
      "project" => "proj",
      "text" => "saving crashes"
    })

    assert commits(dir) == []
    refute File.exists?(Path.join([dir, "proj", "stories"]))
    refute File.exists?(Path.join([dir, "stories"]))
    assert git!(dir, ~w(status --porcelain)) == ""
  end

  # Story and journey files are the product manager's: a work is built from
  # the one in the repository, and the loop writes none (John, 2026-12-05).
  test "a story or journey handed in with its text writes no file and makes no commit",
       %{tmp_dir: dir} do
    repo!(dir)

    Workflow.Run.step(%{
      "kind" => "story",
      "id" => "s1",
      "root" => dir,
      "project" => "proj",
      "text" => "A user can log in.",
      "criteria" => ["the user logs in"]
    })

    Workflow.Run.step(%{
      "kind" => "journey",
      "id" => "j1",
      "root" => dir,
      "project" => "proj",
      "text" => "Sign up.",
      "stages" => ["the visitor signs up"]
    })

    assert commits(dir) == []
    refute File.exists?(Path.join([dir, "proj", "stories"]))
    refute File.exists?(Path.join([dir, "proj", ".code_my_spec"]))
    assert git!(dir, ~w(status --porcelain)) == ""
  end

  test "the story file in the repository is not written over by the text a work carries",
       %{tmp_dir: dir} do
    repo!(dir)
    path = Path.join([dir, "proj", ".code_my_spec", "stories", "s1.yml"])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "id: s1\ntitle: As specified\n")
    git!(dir, ~w(add -A))
    git!(dir, ~w(commit -m specified))
    head = git!(dir, ~w(rev-parse HEAD))

    Workflow.Run.step(%{
      "kind" => "story",
      "id" => "s1",
      "root" => dir,
      "project" => "proj",
      "title" => "An earlier draft",
      "text" => "A user can log in.",
      "criteria" => ["the user logs in"]
    })

    assert git!(dir, ~w(rev-parse HEAD)) == head
    assert File.read!(path) == "id: s1\ntitle: As specified\n"
    assert git!(dir, ~w(status --porcelain)) == ""
  end
end
