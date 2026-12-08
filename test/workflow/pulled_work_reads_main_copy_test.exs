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

  # Seen live (2026-12-05): the server's copy was a webhook behind, and the draft
  # it sent was built in place of the story as specified in the repository.
  test "a journey pulled with the server's older content is read from the main copy" do
    older = String.replace(@journey, "it is done", "an earlier draft")
    record = %{"kind" => "journey", "id" => "page-gets-designed", "content" => older}
    assert %{"stages" => ["One: it is done"]} = Workflow.Works.work(record)
  end

  test "one with no file in the main copy is read from the content the server sent" do
    content = String.replace(@journey, "page-gets-designed", "absent")
    record = %{"kind" => "journey", "id" => "absent", "content" => content}
    assert %{"stages" => ["One: it is done"]} = Workflow.Works.work(record)
  end

  # Seen live (2026-12-07): the line fed a journey with only its title, and its
  # specify step stopped it for having no stages.
  test "a journey pulled with only a title for its subject is read from the main copy" do
    record = %{
      "kind" => "journey",
      "id" => "page-gets-designed",
      "subject" => %{"text" => "A title"}
    }

    assert %{"stages" => ["One: it is done"]} = Workflow.Works.work(record)
  end

  test "a journey handed in with its own stages is run as handed in" do
    subject = %{"text" => "A title", "stages" => ["Mine: as handed in"]}
    record = %{"kind" => "journey", "id" => "page-gets-designed", "subject" => subject}
    assert %{"stages" => ["Mine: as handed in"]} = Workflow.Works.work(record)
  end
end
