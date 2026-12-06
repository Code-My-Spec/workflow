defmodule Workflow.Eval.ArchitectTest do
  use ExUnit.Case, async: true

  alias Workflow.Eval.Architect

  defp line(role, event, payload, ts),
    do: %{"role" => role, "event" => event, "payload" => payload, "ts" => ts, "step" => "s"}

  defp call(role, name, input, ts),
    do: line(role, "tool_start", %{"name" => name, "input" => input}, ts)

  @structure ".code_my_spec/architecture/structure.json"

  test "a plan work is read from its transcript: what it read, changed, and why it came back" do
    lines = [
      line(
        "architect",
        "prompt",
        "This message is about the work plan-s1 (plan).\n\nPlan it.",
        "2026-01-01T00:00:00Z"
      ),
      call(
        "architect",
        "bash",
        %{"command" => "cat .code_my_spec/stories/s1.yml; cat #{@structure}"},
        "2026-01-01T00:01:00Z"
      ),
      call("architect", "edit", %{"file_path" => "/w/" <> @structure}, "2026-01-01T00:01:00Z"),
      call(
        "architect",
        "write",
        %{"file_path" => "/w/.code_my_spec/plans/s1.json"},
        "2026-01-01T00:01:00Z"
      ),
      call("architect", "write", %{"file_path" => "/w/lib/app.ex"}, "2026-01-01T00:01:00Z"),
      line(
        "architect",
        "closing",
        %{"error" => nil, "text" => "The story is already built."},
        "2026-01-01T00:01:00Z"
      ),
      line(
        "architect",
        "prompt",
        "This message is about the work plan-s1 (plan).\n\nMerging `main` conflicts: notes.md\nmore",
        "2026-01-01T00:02:00Z"
      ),
      line("architect", "closing", %{"error" => nil, "text" => "Merged."}, "2026-01-01T00:02:30Z")
    ]

    assert %{
             "subject" => "s1",
             "seconds" => 90,
             "turns" => 2,
             "returns" => ["Merging `main` conflicts: notes.md"],
             "tool_calls" => 4,
             "read_story" => true,
             "read_structure" => true,
             "read_notes" => false,
             "changed_structure" => true,
             "ran_check" => false,
             "wrote_outside" => ["/w/lib/app.ex"],
             "already_built" => true
           } = Architect.plan(lines, "plan-s1", "plan")
  end

  test "a build is read for who read the plan, whether the coder read it first, and the plan check's returns" do
    lines = [
      line("qa", "prompt", "Write one test.", "2026-01-01T00:00:00Z"),
      line("coder", "prompt", "Make it pass.", "2026-01-01T00:01:00Z"),
      call("coder", "edit", %{"file_path" => "lib/a.ex"}, "2026-01-01T00:02:00Z"),
      line(
        "coder",
        "assistant",
        %{"content" => [%{"input" => %{"command" => "cat .code_my_spec/plans/s1.json"}}]},
        "2026-01-01T00:03:00Z"
      ),
      line(
        "coder",
        "prompt",
        "lib/b.ex [outside-plan] lib/b.ex is in B, which this work's plan does not touch",
        "2026-01-01T00:04:00Z"
      )
    ]

    assert %{
             "plan_read_by" => ["coder"],
             "coder_read_first" => false,
             "outside_plan_returns" => 1,
             "roles" => ["qa", "coder"]
           } = build = Architect.build(lines, "s1")

    plan = Architect.plan([], "plan-s1", "plan")
    findings = Architect.findings([plan], [build])
    assert Enum.any?(findings, &(&1 =~ "QA that never read the plan"))
    assert Enum.any?(findings, &(&1 =~ "changed a file before reading the plan"))
    assert Enum.any?(findings, &(&1 =~ "sent back by the plan check"))
  end

  test "a build whose agent looked for the plan under the story's short id is found" do
    lines = [
      %{
        "event" => "tool_start",
        "role" => "coder",
        "ts" => "2026-12-05T04:48:08Z",
        "payload" => %{
          "name" => "bash",
          "input" => %{"command" => "cat .code_my_spec/plans/7j63sjct.json"}
        }
      }
    ]

    assert %{"plan_misnamed_by" => ["coder"], "plan_read_by" => []} =
             Workflow.Eval.Architect.build(lines, "the-backlog-is-ranked")

    named =
      put_in(
        lines,
        [Access.at(0), "payload", "input", "command"],
        "cat .code_my_spec/plans/the-backlog-is-ranked.json"
      )

    assert %{"plan_misnamed_by" => []} =
             Workflow.Eval.Architect.build(named, "the-backlog-is-ranked")
  end

  test "the build briefs name the plan by the work's id, not the id inside the story file" do
    for kind <- ["story", "journey"] do
      brief = File.read!(Application.app_dir(:workflow, "priv/workflows/#{kind}.json"))
      assert brief =~ "plans/<this work's id>.json"
      assert brief =~ "not the short `id` written inside that file"
    end
  end

  @tag :tmp_dir
  test "the audit finds a project's plan works and the builds they were for", %{tmp_dir: dir} do
    {_, 0} = System.cmd("git", ~w(init -q), cd: dir)
    conversations = Path.join(dir, ".git/workflow/conversations")
    File.mkdir_p!(conversations)
    row = &Jason.encode!(line(&1, "prompt", "Do it.", "2026-01-01T00:00:00Z"))
    File.write!(Path.join(conversations, "plan-s1.jsonl"), row.("architect") <> "\n{torn")
    File.write!(Path.join(conversations, "s1.jsonl"), row.("coder") <> "\n")
    File.write!(Path.join(conversations, "other.jsonl"), row.("coder") <> "\n")

    assert %{"plans" => [%{"work" => "plan-s1"}], "builds" => [%{"work" => "s1"}]} =
             audit = Architect.audit(dir)

    assert Architect.summary(audit) =~ "architect works (1):"
  end
end
