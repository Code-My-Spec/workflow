defmodule Workflow.AgentsTest do
  # Not async: the Alloy run is swapped for the whole application.
  use ExUnit.Case

  @moduletag :tmp_dir

  alias Workflow.Agents

  test "a reviewer's decide keeps the gaps it names, and none when it names none" do
    {:ok, decided} = Agent.start_link(fn -> nil end)
    [decide] = Agents.decide(%{decides: true}, decided)

    assert {:ok, "Recorded."} =
             decide.execute.(
               %{
                 "decision" => "pass",
                 "note" => "ok",
                 "gaps" => ["No test for an empty cart.", ""]
               },
               %{}
             )

    assert Agent.get(decided, & &1) == %{
             "status" => "pass",
             "note" => "ok",
             "gaps" => ["No test for an empty cart."]
           }

    assert {:ok, "Recorded."} = decide.execute.(%{"decision" => "pass"}, %{})
    assert Agent.get(decided, & &1) == %{"status" => "pass", "note" => nil}
  end

  test "static-review: a reviewer's prompt carries the section, a coder's does not" do
    Application.put_env(:workflow, :cmd, fn
      "git", ["diff", "--stat", "main...HEAD"], _opts -> {" 1 file changed, 2 insertions(+)\n", 0}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :cmd) end)

    work = %{"root" => "/root"}
    snapshot = %{main: "main"}

    reviewer = %{name: "review", actor: :reviewer, note: "Review it.", agent: %{decides: true}}
    coder = %{name: "work", actor: :coder, note: "Fix it.", agent: %{}}

    assert Agents.message(reviewer, work, [], snapshot) =~ "1 file changed, 2 insertions(+)"
    refute Agents.message(coder, work, [], snapshot) =~ "1 file changed, 2 insertions(+)"
  end

  test "browser-for-pages: criterion 1 every agent of a work runs its shell commands with AGENT_BROWSER_SESSION set to the work's id",
       %{tmp_dir: dir} do
    test = self()
    # A real, empty repo: the agent's step reads what the owner said from its git dir.
    {_, 0} = System.cmd("git", ["init", "-q"], cd: dir)

    # Stands in for Alloy.run, as :agents_run and :manager_run do elsewhere.
    Application.put_env(:workflow, :alloy_run, fn _message, opts ->
      send(test, {:alloy_opts, opts})
      {:ok, %{status: :completed, turns: 1, messages: []}}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :alloy_run) end)

    step = %{
      name: "work",
      actor: :coder,
      note: "Fix it.",
      agent: %{tools: [:bash], brief: "Fix it."}
    }

    work = %{
      "id" => "dog-list",
      "root" => dir,
      "agent" => %{"provider" => "anthropic", "key" => "k"}
    }

    Agents.run(step, work)

    assert_receive {:alloy_opts, opts}, 1_000
    assert opts[:context][:bash_env]["AGENT_BROWSER_SESSION"] == "dog-list"
  end

  test "a work's agent resumes the Claude Code session its last step ended in", %{tmp_dir: dir} do
    test = self()
    {_, 0} = System.cmd("git", ["init", "-q"], cd: dir)
    session = %{session_id: "s1", sent_upto: 1, prefix_hash: 7}

    Application.put_env(:workflow, :alloy_run, fn message, opts ->
      send(test, {:provider, opts[:provider]})
      kept = opts[:messages] ++ [%{role: :user, content: message}]
      {:ok, %{status: :completed, turns: 1, messages: kept, metadata: %{provider_state: session}}}
    end)

    on_exit(fn ->
      Application.delete_env(:workflow, :alloy_run)
      Agents.forget("resumed")
    end)

    step = %{name: "work", actor: :coder, note: "Fix it.", agent: %{tools: [], brief: "Fix it."}}
    work = %{"id" => "resumed", "root" => dir, "agent" => %{"provider" => "claude-code"}}

    Agents.run(step, work)
    assert_receive {:provider, {AlloyClaudeCode, first}}, 1_000
    refute Map.has_key?(first, :provider_state)

    Agents.run(step, work)
    assert_receive {:provider, {AlloyClaudeCode, %{provider_state: ^session}}}, 1_000
  end

  test "a persistent agent is one conversation across works, kept on disk, told which work each message is about",
       %{tmp_dir: dir} do
    test = self()
    {_, 0} = System.cmd("git", ["init", "-q"], cd: dir)
    file = Path.join(Path.dirname(Workflow.Run.works_dir()), "product.bin")
    File.rm(file)
    session = %{session_id: "s1", sent_upto: 1, prefix_hash: 7}

    Application.put_env(:workflow, :alloy_run, fn message, opts ->
      send(test, {:turn, message, opts})
      kept = opts[:messages] ++ [%{role: :user, content: message}]
      {:ok, %{status: :completed, turns: 1, messages: kept, metadata: %{provider_state: session}}}
    end)

    on_exit(fn ->
      Application.delete_env(:workflow, :alloy_run)
      File.rm(file)
    end)

    step = %{
      name: "interview",
      actor: :product,
      note: "Start on it.",
      agent: %{tools: [:read], brief: "You are the product manager.", persistent: true}
    }

    work = fn id, text ->
      %{
        "id" => id,
        "kind" => "interview",
        "root" => dir,
        "repo" => "/main/copy",
        "text" => text,
        "agent" => %{"provider" => "claude-code"}
      }
    end

    Agents.run(step, work.("one", "A tool library."))
    assert_receive {:turn, first, opts}, 1_000
    assert first =~ "about the work one (interview)"
    assert first =~ "A tool library."
    assert opts[:messages] == []
    assert {AlloyClaudeCode, %{workdir: "/main/copy"}} = opts[:provider]
    assert opts[:working_directory] == dir

    # Another work, and nothing in memory: the conversation comes back from its file.
    Agents.forget("one")
    Agents.run(step, work.("two", "Late fees."))
    assert_receive {:turn, second, opts}, 1_000
    assert second =~ "about the work two (interview)"
    assert second =~ "Late fees."
    assert [%{content: ^first}] = opts[:messages]
    assert {AlloyClaudeCode, %{provider_state: ^session}} = opts[:provider]

    # Back on the first work: its text is not said again.
    Agents.run(step, work.("one", "A tool library."))
    assert_receive {:turn, third, opts}, 1_000
    assert third =~ "about the work one"
    refute third =~ "A tool library."
    assert length(opts[:messages]) == 2

    # Handed in again under the same id with other words (a replan's reason):
    # seen live, 2026-12-07, the reason was never shown. It is said, once.
    Agents.run(step, work.("one", "Plan it again: stage shipped is deferred."))
    assert_receive {:turn, fourth, _opts}, 1_000
    assert fourth =~ "Plan it again: stage shipped is deferred."

    Agents.run(step, work.("one", "Plan it again: stage shipped is deferred."))
    assert_receive {:turn, fifth, _opts}, 1_000
    refute fifth =~ "Plan it again"
  end

  test "a persistent agent whose session the CLI no longer has goes on in a fresh one, with the whole conversation",
       %{tmp_dir: dir} do
    test = self()
    {_, 0} = System.cmd("git", ["init", "-q"], cd: dir)
    file = Path.join(Path.dirname(Workflow.Run.works_dir()), "product.bin")
    File.mkdir_p!(Path.dirname(file))
    gone = %{session_id: "gone", sent_upto: 1, prefix_hash: 7}
    said = [%{role: :user, content: "earlier"}]
    File.write!(file, :erlang.term_to_binary({said, gone, ["one"]}))

    Application.put_env(:workflow, :alloy_run, fn _message, opts ->
      send(test, {:turn, opts})

      case opts[:provider] do
        {_, %{provider_state: %{session_id: "gone"}}} ->
          {:error,
           %{error: ~s(claude exec failed: "startup_failure_reason" => "resume_target_not_found")}}

        _fresh ->
          {:ok, %{status: :completed, turns: 1, messages: opts[:messages]}}
      end
    end)

    on_exit(fn ->
      Application.delete_env(:workflow, :alloy_run)
      File.rm(file)
    end)

    step = %{
      name: "interview",
      actor: :product,
      note: "Go on.",
      agent: %{tools: [:read], brief: "You are the product manager.", persistent: true}
    }

    work = %{
      "id" => "one",
      "kind" => "interview",
      "root" => dir,
      "repo" => "/main/copy",
      "agent" => %{"provider" => "claude-code"}
    }

    ExUnit.CaptureLog.capture_log(fn ->
      assert {_review, nil} = Agents.run(step, work)
    end)

    assert_receive {:turn, opts}, 1_000
    assert {_, %{provider_state: ^gone}} = opts[:provider]
    assert_receive {:turn, opts}, 1_000
    refute opts[:provider] |> elem(1) |> Map.has_key?(:provider_state)
    assert opts[:messages] == said
  end

  test "browser-for-pages: criterion 2 agents of two works see two different AGENT_BROWSER_SESSION values",
       %{tmp_dir: dir} do
    test = self()
    {_, 0} = System.cmd("git", ["init", "-q"], cd: dir)

    Application.put_env(:workflow, :alloy_run, fn _message, opts ->
      send(test, {:alloy_opts, opts})
      {:ok, %{status: :completed, turns: 1, messages: []}}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :alloy_run) end)

    step = %{
      name: "work",
      actor: :coder,
      note: "Fix it.",
      agent: %{tools: [:bash], brief: "Fix it."}
    }

    agent = %{"provider" => "anthropic", "key" => "k"}

    for id <- ["dog-list", "cat-list"],
        do: Agents.run(step, %{"id" => id, "root" => dir, "agent" => agent})

    assert_receive {:alloy_opts, first}, 1_000
    assert_receive {:alloy_opts, second}, 1_000

    sessions = for opts <- [first, second], do: opts[:context][:bash_env]["AGENT_BROWSER_SESSION"]
    assert Enum.sort(sessions) == ["cat-list", "dog-list"]
  end

  test "agents-commit-no-ignored-files: every agent that writes is told never to add an ignored path; one that only reads is not",
       %{tmp_dir: dir} do
    test = self()
    {_, 0} = System.cmd("git", ["init", "-q"], cd: dir)

    Application.put_env(:workflow, :alloy_run, fn _message, opts ->
      send(test, {:alloy_opts, opts})
      {:ok, %{status: :completed, turns: 1, messages: []}}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :alloy_run) end)

    work = %{"id" => "w", "root" => dir, "agent" => %{"provider" => "anthropic", "key" => "k"}}

    for agent <- [
          Workflow.Workflows.steps!("issue") |> hd() |> Map.fetch!(:agent),
          Workflow.Parts.qa("criterion", "story")
        ] do
      Agents.run(%{name: "fix", actor: :coder, note: "Fix it.", agent: agent}, work)
      assert_receive {:alloy_opts, opts}, 1_000
      assert opts[:system_prompt] =~ "Never add a path git ignores"
    end

    reader = %{tools: [:read, :bash], brief: "Review it."}
    Agents.run(%{name: "review", actor: :reviewer, note: "Review it.", agent: reader}, work)
    assert_receive {:alloy_opts, opts}, 1_000
    refute opts[:system_prompt] =~ "ignores"
  end

  test "coder-builds-its-own-story: the QA, coder and reviewer briefs say the work is this story's criteria and nothing from another story file" do
    for brief <- [
          Workflow.Parts.qa("criterion", "story").brief,
          Workflow.Parts.coder("story").brief,
          Workflow.Parts.reviewer("story", "criteria").brief
        ] do
      assert brief =~ "Your work is this story's criteria"
      assert brief =~ "nothing from another story file"
      assert brief =~ "`stories/*.yml`"
    end
  end

  test "coder-builds-its-own-story: an agent's first message names the work's own criteria, and only then" do
    step = %{name: "work", actor: :coder, note: "Make it pass.", agent: %{}}

    work = %{
      "id" => "public-auction-page",
      "text" => "A public page",
      "criteria" => ["lists lots", "shows bids"]
    }

    first = Agents.message(step, work, [])

    assert first =~
             "This work's own criteria, and no other story's:\n1. lists lots\n2. shows bids"

    refute Agents.message(step, work, [%{role: :user, content: "before"}]) =~ "lists lots"

    # A story handed in with rules is shown one criterion per enforced scenario.
    ruled = %{
      "text" => "t",
      "rules" => [
        %{
          "rule" => "Bids",
          "scenarios" => [
            %{"happy_path" => "one wins", "enforce" => true},
            %{"happy_path" => "cut"}
          ]
        }
      ]
    }

    assert Agents.message(step, ruled, []) =~ "1. Bids one wins"

    # An issue has no criteria; nothing is said of them.
    refute Agents.message(step, %{"text" => "fix it"}, []) =~ "own criteria"
  end

  test "coder-builds-its-own-story: criterion 1 a story in the story's shape shows its own title and story, so no agent reads it off a story file" do
    work = %{
      "kind" => "story",
      "id" => "public-auction-page",
      "title" => "Public auction page",
      "story" => "As a visitor I want to see an auction's lots.",
      "rules" => [
        %{
          "rule" => "Lots are listed",
          "scenarios" => [%{"happy_path" => "a visitor sees them", "enforce" => true}]
        }
      ]
    }

    for {name, actor} <- [specify: :qa, work: :coder, review: :reviewer] do
      first =
        Agents.message(%{name: to_string(name), actor: actor, note: nil, agent: %{}}, work, [])

      assert first =~ "Public auction page"
      assert first =~ "As a visitor I want to see an auction's lots."

      assert first =~
               "This work's own criteria, and no other story's:\n1. Lots are listed a visitor sees them"
    end
  end
end
