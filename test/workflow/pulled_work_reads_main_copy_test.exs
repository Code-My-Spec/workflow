defmodule Workflow.PulledWorkReadsMainCopyTest do
  # Not async: sets the application's manager.
  use ExUnit.Case, async: false

  @journey """
  slug: page-gets-designed
  title: "A page"
  stages:
    - id: one
      name: One
      done_when: "it is done"
      stories: []
  """

  setup do
    repo = Path.join(System.tmp_dir!(), "pulled-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(repo, ".code_my_spec/journeys"))
    File.write!(Path.join(repo, ".code_my_spec/journeys/page-gets-designed.yml"), @journey)
    was = Application.get_env(:workflow, :manager)
    Application.put_env(:workflow, :manager, %{"repo" => repo})

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :manager, was),
        else: Application.delete_env(:workflow, :manager)

      File.rm_rf!(repo)
    end)
  end

  test "a journey pulled with no content is read from the main copy" do
    record = %{"kind" => "journey", "id" => "page-gets-designed", "content" => nil}
    assert %{"stages" => ["One: it is done"]} = Workflow.Works.work(record)
  end

  test "one with no file there is run as it came" do
    record = %{"kind" => "journey", "id" => "absent", "content" => nil}
    refute Map.has_key?(Workflow.Works.work(record), "stages")
  end
end
