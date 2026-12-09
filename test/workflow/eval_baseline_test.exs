defmodule Workflow.Eval.BaselineTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  alias Workflow.Eval.Baseline

  @a String.duplicate("a", 40)
  @b String.duplicate("b", 40)
  @c String.duplicate("c", 40)

  defp repo(dir) do
    repo = Path.join(dir, "shop")
    File.mkdir_p!(repo)
    {_, 0} = System.cmd("git", ~w(init -q), cd: repo)
    repo
  end

  defp results(repo, id, results) do
    path = Path.join([repo, ".git", "workflow", "#{id}.json"])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Jason.encode!(results))
  end

  defp conversation(repo, name, lines) do
    path = Path.join([repo, ".git", "workflow", "conversations", "#{name}.jsonl"])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Enum.map_join(lines, &(Jason.encode!(&1) <> "\n")))
  end

  defp by(at, step \\ "work"), do: %{"by" => %{"at" => at, "from" => 1, "step" => step}}

  defp line(event, payload, step \\ "work", ts \\ "2026-03-02T10:00:00Z"),
    do: %{
      "ts" => ts,
      "work" => "w1",
      "step" => step,
      "role" => "coder",
      "event" => event,
      "payload" => payload
    }

  defp row(rows, key, value), do: Enum.find(rows, &(&1[key] == value))

  test "kinds and outcomes are counted, a work with no promote is open, a skipped CI is no run",
       %{tmp_dir: dir} do
    repo = repo(dir)

    results(repo, "landed", %{
      "work" => %{"kind" => "issue", "id" => "landed"},
      @a =>
        Map.merge(by("2026-03-01T09:00:00Z"), %{
          "review" => %{"status" => "fail", "gaps" => ["no test", "wrong page"]},
          "ci" => %{"verdict" => "red", "failing" => ["t1"], "flaky" => ["t2"]},
          "certify" => %{"status" => "failed"}
        }),
      @b =>
        Map.merge(by("2026-03-01T10:00:00Z", "fix"), %{
          "review" => %{"status" => "pass"},
          "ci" => %{"verdict" => "green", "failing" => [], "flaky" => []},
          "certify" => %{"status" => "passed"},
          "promote" => %{"status" => "promoted", "commit" => @c}
        })
    })

    results(repo, "open", %{
      "work" => %{"kind" => "issue", "id" => "open"},
      @c => Map.put(by("2026-03-02T09:00:00Z"), "ci", %{"verdict" => "skipped"})
    })

    results(repo, "stopped", %{
      "work" => %{"kind" => "story", "id" => "stopped"},
      "stopped" => %{"at" => "2026-03-03T00:00:00Z", "reason" => "stuck"}
    })

    results(repo, "cancelled", %{
      "work" => %{"kind" => "story", "id" => "cancelled"},
      "stopped" => %{"at" => "2026-03-03T00:00:00Z", "reason" => "stuck"},
      "cancelled" => %{"at" => "2026-03-04T00:00:00Z"}
    })

    results(repo, "asked", %{
      "work" => %{"kind" => "interview", "id" => "asked"},
      "rounds" => [
        %{
          "round" => 1,
          "answers" => [
            %{"title" => "Who?", "answer" => "Me"},
            %{"title" => "Why?", "answer" => "So"}
          ]
        },
        %{"round" => 2, "answers" => [%{"title" => "When?", "answer" => "Now"}]},
        %{"round" => 3, "questions" => [%{"title" => "Unanswered?"}]}
      ]
    })

    %{"kinds" => kinds} = Baseline.project(repo)

    issue = row(kinds, "kind", "issue")
    assert %{"works" => 2, "landed" => 1, "open" => 1, "stopped" => 0, "cancelled" => 0} = issue
    assert %{"commits_median" => 2, "reviews_median" => 2, "gaps_median" => 2} = issue

    assert %{
             "ci_red" => 1,
             "ci_runs" => 2,
             "flaky" => 1,
             "certify_failed" => 1,
             "certify_runs" => 2
           } = issue

    assert issue["answered"] == nil

    assert %{"works" => 2, "stopped" => 1, "cancelled" => 1, "commits_median" => nil} =
             row(kinds, "kind", "story")

    assert %{"answer_rounds_median" => 2, "answered" => 3} = row(kinds, "kind", "interview")

    printed = Baseline.print(Baseline.run([repo]))
    assert printed =~ "| shop | issue | 2 | 1 | 0 | 0 | 1 | 2 | 2 | 2 | 1/2 | 1 | 1/2 | - | - |"
  end

  test "a triage work, whose workflow promotes nothing, landed once its step passed" do
    tree = String.duplicate("a", 40)
    passed = %{"work" => %{"kind" => "triage"}, tree => %{"triage" => %{"status" => "pass"}}}
    running = %{"work" => %{"kind" => "triage"}, tree => %{"by" => %{"step" => "triage"}}}
    reviewed = %{"work" => %{"kind" => "issue"}, tree => %{"review" => %{"status" => "pass"}}}

    assert Workflow.Eval.Baseline.outcome(passed) == "landed"
    assert Workflow.Eval.Baseline.outcome(running) == "open"
    assert Workflow.Eval.Baseline.outcome(reviewed) == "open"
  end

  test "a work with no conversation file has no transcript", %{tmp_dir: dir} do
    repo = repo(dir)
    results(repo, "w1", %{"work" => %{"kind" => "issue"}, @a => by("2026-03-01T09:00:00Z")})
    results(repo, "w2", %{"work" => %{"kind" => "issue"}, @b => by("2026-03-01T09:00:00Z")})

    conversation(repo, "w1", [
      line("prompt", "Fix it."),
      line("closing", %{"status" => "completed", "turns" => 3})
    ])

    project = Baseline.project(repo)

    assert project["transcripts"] == %{"had" => 1, "of" => 2}
    assert Baseline.print(%{"projects" => [project]}) =~ "shop: 1 of 2 works had a transcript"
  end

  test "two prompts before a closing are two runs, the first unclosed" do
    tool_result = %{
      "role" => "user",
      "content" => [
        %{"type" => "tool_result", "is_error" => true},
        %{"type" => "tool_result", "is_error" => nil}
      ]
    }

    runs =
      Baseline.runs([
        line("system", %{"system_prompt" => "You code.", "tools" => ["bash"]}),
        line("prompt", "Fix it."),
        line("tool_start", %{"name" => "bash"}),
        line("prompt", "Fix it.\n\n" <> Workflow.Run.uncommitted_note()),
        line("tool_start", %{"name" => "bash"}),
        line("tool_start", %{"name" => "bash"}),
        line("tool_result", tool_result),
        line("assistant", %{"role" => "assistant", "content" => "Done."}),
        line("closing", %{"status" => "completed", "turns" => 4}),
        line("prompt", "Review it.", "review"),
        line("closing", %{"status" => "error", "turns" => 1}, "review")
      ])

    assert [
             %{"step" => "work", "status" => "unclosed", "tool_calls" => 1, "nudged" => false},
             %{
               "step" => "work",
               "status" => "completed",
               "turns" => 4,
               "tool_calls" => 2,
               "nudged" => true
             },
             %{"step" => "review", "status" => "error"}
           ] = runs

    [work, review] = Enum.sort_by(Baseline.steps(runs), & &1["step"], :desc)

    assert %{"runs" => 2, "turns_median" => 4, "tool_calls_median" => 1.5, "nudged" => 1} = work

    assert %{"not_completed" => %{"unclosed" => 1}, "tool_errors" => 1, "tool_results" => 2} =
             work

    assert review["not_completed"] == %{"error" => 1}
  end

  test "the manager's runs, with no step, are counted by role" do
    manager = %{"ts" => "2026-03-02T10:00:00Z", "work" => nil, "step" => nil, "role" => "manager"}

    [run] =
      Baseline.runs([
        Map.merge(manager, %{"event" => "prompt", "payload" => "A work landed."}),
        Map.merge(manager, %{
          "event" => "closing",
          "payload" => %{"status" => "completed", "turns" => 2}
        })
      ])

    assert %{"step" => "manager", "status" => "completed", "turns" => 2} = run
  end

  test "--since keeps works by their earliest commit and runs by their prompt", %{tmp_dir: dir} do
    repo = repo(dir)

    results(repo, "old", %{
      "work" => %{"kind" => "issue"},
      @a => by("2026-02-27T09:00:00Z"),
      @b => by("2026-03-02T09:00:00Z")
    })

    results(repo, "new", %{"work" => %{"kind" => "issue"}, @c => by("2026-03-01T00:00:01Z")})
    results(repo, "unstarted", %{"work" => %{"kind" => "issue"}})

    conversation(repo, "new", [
      line("prompt", "Old.", "work", "2026-02-28T23:59:59Z"),
      line("closing", %{"status" => "completed"}, "work", "2026-03-01T00:10:00Z"),
      line("prompt", "New.", "work", "2026-03-01T01:00:00Z"),
      line("closing", %{"status" => "completed"}, "work", "2026-03-01T01:10:00Z")
    ])

    assert [%{"works" => 3}] = Baseline.project(repo)["kinds"]

    project = Baseline.project(repo, "2026-03-01")
    assert [%{"works" => 1}] = project["kinds"]
    assert [%{"runs" => 1}] = project["steps"]
    assert project["transcripts"] == %{"had" => 1, "of" => 1}
  end

  test "with no repository named, the loop home's manager repo and each project's are read",
       %{tmp_dir: dir} do
    write = fn path, repo ->
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, Jason.encode!(%{"manager" => %{"repo" => repo}}))
    end

    write.(Path.join(dir, "config.json"), "/repos/one")
    write.(Path.join([dir, "projects", "b", "config.json"]), "/repos/two")
    write.(Path.join([dir, "projects", "c", "config.json"]), "/repos/one")
    File.mkdir_p!(Path.join([dir, "projects", "empty"]))

    assert Baseline.repos(dir) == ["/repos/one", "/repos/two"]
  end

  defp manager_runs(prompts) do
    prompts
    |> Enum.with_index()
    |> Enum.flat_map(fn {prompt, n} ->
      at = "2026-03-02T10:#{String.pad_leading(to_string(n), 2, "0")}:00Z"
      manager = %{"ts" => at, "work" => nil, "step" => nil, "role" => "manager"}

      [
        Map.merge(manager, %{"event" => "prompt", "payload" => prompt}),
        Map.merge(manager, %{"event" => "closing", "payload" => %{"status" => "completed"}})
      ]
    end)
    |> Baseline.runs()
  end

  defp alert(work, minutes),
    do:
      "The server sees issue #{work} stalled: nothing for #{minutes} minutes at 3f9a2c1d. Look at it."

  test "a prompt repeats across differing numbers, not across different works" do
    load =
      manager_runs([
        alert("i1", 47),
        alert("i2", 47),
        alert("i1", 48),
        Workflow.Manager.news_heading() <>
          "- [note] a row (me, 2026-03-01, id 9)\n\n" <> alert("i1", 49)
      ])
      |> Baseline.manager_load([])

    assert %{"runs" => 4, "repeated" => 2, "landed" => 0, "runs_per_landed" => nil} = load
    assert load["most_repeated"]["count"] == 3
    assert load["most_repeated"]["prompt"] =~ "issue i1 stalled: nothing for # minutes at #."

    assert Baseline.print(%{"projects" => [project_with(load)]}) =~
             "| shop | 4 | 0 | - | 2/4 | alert 4 |"
  end

  test "runs per landed work, to one decimal" do
    landed = %{@a => %{"promote" => %{"status" => "promoted"}}}

    load =
      Baseline.manager_load(manager_runs(["a", "b", "c", "d"]), [landed, landed, landed, %{}])

    assert %{"landed" => 3, "runs_per_landed" => 1.3} = load
    assert Baseline.print(%{"projects" => [project_with(load)]}) =~ "| shop | 4 | 3 | 1.3 |"
  end

  test "each run's cause is read from its prompt's opening" do
    message =
      Workflow.Messages.stamped(%{"id" => "m1", "from" => "support", "text" => "Hello."})

    prompts = [
      alert("i1", 5),
      Workflow.Run.notice("issue", "i1", "done"),
      Workflow.Run.notice("page-design", "home-page", "stopped at work: stuck"),
      message,
      "Why did i1 stop?"
    ]

    assert Enum.map(prompts, &Baseline.cause/1) == ~w(alert notice notice message other)

    load = Baseline.manager_load(manager_runs(prompts), [])
    assert load["by_cause"] == %{"alert" => 1, "notice" => 2, "message" => 1, "other" => 1}

    assert Baseline.print(%{"projects" => [project_with(load)]}) =~
             "alert 1, notice 2, message 1, other 1"
  end

  defp project_with(load) do
    %{
      "project" => "shop",
      "kinds" => [],
      "steps" => [],
      "manager" => load,
      "transcripts" => %{"had" => 0, "of" => 0}
    }
  end
end
