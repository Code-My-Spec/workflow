defmodule Workflow.JourneyFileInTheAppsFolderTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  @journey """
  slug: j1
  title: "From A to B"
  after: [earlier]
  stages:
    - id: first
      name: First
      done_when: "They did: the first thing"
      stories: [abc]
    - id: second
      name: Second
      done_when: The second thing shows
      stories: []
  """

  test "a journey is read from .code_my_spec/journeys/<id>.yml, its stages one line each, its after dropped",
       %{tmp_dir: dir} do
    File.mkdir_p!(Path.join(dir, ".code_my_spec/journeys"))
    File.write!(Path.join(dir, ".code_my_spec/journeys/j1.yml"), @journey)
    work = %{"kind" => "journey", "id" => "j1"}

    assert Workflow.StoryFile.located(work, dir) == ".code_my_spec/journeys/j1.yml"
    assert {:ok, journey} = Workflow.StoryFile.recorded(work, dir)

    assert journey["stages"] == [
             "First: They did: the first thing",
             "Second: The second thing shows"
           ]

    assert journey["title"] == "From A to B"
    refute Map.has_key?(journey, "after")
  end

  test "a story is still looked for only in the stories folders", %{tmp_dir: dir} do
    assert Workflow.StoryFile.paths(%{"kind" => "story", "id" => "s1"}) ==
             [".code_my_spec/stories/s1.yml", "stories/s1.yml"]

    assert Workflow.StoryFile.located(%{"kind" => "journey", "id" => "j2"}, dir) ==
             "stories/j2.yml"
  end

  @tag :tmp_dir
  test "a journey handed in whole is never written over the app's own file", %{tmp_dir: dir} do
    File.mkdir_p!(Path.join(dir, ".code_my_spec/journeys"))
    File.write!(Path.join(dir, ".code_my_spec/journeys/j1.yml"), "slug: j1\n")
    work = %{"kind" => "journey", "id" => "j1", "stages" => ["One: done"]}

    assert Workflow.StoryFile.located(work, dir) == ".code_my_spec/journeys/j1.yml"
    assert Workflow.StoryFile.path(work, dir) == "stories/j1.yml"
  end
end
