defmodule Workflow.WriteTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  defp write(dir, path, content),
    do:
      Workflow.Write.execute(%{"file_path" => path, "content" => content}, %{
        working_directory: dir
      })

  test "a story file is saved with the ids it lacks; one with an unmarked scenario is refused",
       %{tmp_dir: dir} do
    path = ".code_my_spec/stories/s1.yml"
    story = "title: T\nrules:\n  - rule: R\n    scenarios:\n      - happy_path: works\n"

    assert {:error, refused} = write(dir, path, story)
    assert refused =~ "scenario 1 of rule 1"
    refute File.exists?(Path.join(dir, path))

    assert {:ok, _said} = write(dir, path, story <> "        enforce: false\n")
    saved = Workflow.StoryFile.read(File.read!(Path.join(dir, path)))

    assert %{"story_id" => <<_::binary-size(8)>>, "rules" => [%{"id" => _, "scenarios" => [s]}]} =
             saved

    assert %{"id" => <<_::binary-size(8)>>, "enforce" => "false", "happy_path" => "works"} = s

    assert {:ok, _said} = write(dir, "notes.yml", "anything")
  end

  test "a story with no rules yet is saved, and what is saved is not refused when it lands",
       %{tmp_dir: dir} do
    for {name, story} <- [{"empty", "title: T\nrules: []\n"}, {"none", "title: T\n"}] do
      path = ".code_my_spec/stories/#{name}.yml"

      assert {:ok, _said} = write(dir, path, story)
      saved = File.read!(Path.join(dir, path))

      # The saved file has no `rules:` line, and the landing check reads it as none.
      refute saved =~ "rules"
      assert Workflow.Write.refused(saved) == nil
    end

    assert {:error, _no_title} = write(dir, ".code_my_spec/stories/untitled.yml", "rules: []\n")
  end

  test "a story file whose scenario puts its words under any key but happy_path or failure_path is refused",
       %{tmp_dir: dir} do
    path = ".code_my_spec/stories/s1.yml"

    scenario =
      &"title: T\nrules:\n  - rule: R\n    scenarios:\n      - #{&1}: words\n        enforce: true\n"

    for key <- ["happy", "fails"] do
      assert {:error, refused} = write(dir, path, scenario.(key))
      assert refused =~ "`happy_path`"
      assert refused =~ "scenario 1 of rule 1"
      refute File.exists?(Path.join(dir, path))
    end

    assert {:ok, _said} = write(dir, path, scenario.("failure_path"))
  end
end
