defmodule Workflow.Eval.Baseline do
  @moduledoc """
  A baseline scorecard of every workflow, read from what finished and running
  works already left on disk: no model is called and nothing is asserted.

  Per project repository it reads `<git common dir>/workflow/`: each work's
  results file (`<id>.json`) and the conversation files beside them
  (`conversations/<name>.jsonl`). From the results it counts, per kind of
  work, how works ended and what it took to land them; from the conversations,
  per step, how the agent runs went. A finished work's conversation used to be
  deleted, so a work without one is counted as having no transcript, never as
  zero runs.

  Each count is a plain function over decoded maps, so it can be tested on
  small invented fixtures.
  """

  @tree ~r/\A[0-9a-f]{40,64}\z/
  @asked ~w(interview specify)

  @doc """
  The repositories the loop home `home` configures: the manager's `repo` in
  its `config.json` and each `projects/*/config.json`'s, each once.
  """
  @spec repos(String.t()) :: [String.t()]
  def repos(home) do
    [
      Path.join(home, "config.json")
      | Path.wildcard(Path.join([home, "projects", "*", "config.json"]))
    ]
    |> Enum.map(&configured_repo/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp configured_repo(file) do
    with {:ok, body} <- File.read(file),
         {:ok, %{"manager" => %{"repo" => "" <> repo}}} <- Jason.decode(body),
         do: repo,
         else: (_none -> nil)
  end

  @doc """
  The scorecard of each repository in `repos`. `since`, an ISO date or time,
  keeps only works whose earliest commit (`by.at`) is at or after it, and runs
  whose prompt is.
  """
  @spec run([String.t()], keyword()) :: map()
  def run(repos, opts \\ []) do
    since = opts[:since]
    %{"since" => since, "projects" => Enum.map(repos, &project(&1, since))}
  end

  @doc "One repository's scorecard."
  @spec project(String.t(), String.t() | nil) :: map()
  def project(repo, since \\ nil) do
    dir = workflow_dir(repo)
    works = dir |> read_works() |> Enum.filter(fn {_id, work} -> since?(began(work), since) end)
    names = conversation_names(dir)

    runs =
      names |> Enum.flat_map(&runs(read_lines(dir, &1))) |> Enum.filter(&since?(&1["at"], since))

    %{
      "project" => Path.basename(repo),
      "repo" => repo,
      "kinds" => kinds(works),
      "steps" => steps(runs),
      "transcripts" => %{
        "had" => Enum.count(works, fn {id, _work} -> id in names end),
        "of" => length(works)
      }
    }
  end

  # Untimed works and runs are kept only when nothing is filtered. ISO times in
  # UTC compare as strings, and a bare date sorts before every time that day.
  defp since?(_at, nil), do: true
  defp since?(nil, _since), do: false
  defp since?(at, since), do: at >= since

  defp workflow_dir(repo) do
    {out, 0} =
      System.cmd("git", ~w(rev-parse --path-format=absolute --git-common-dir),
        cd: repo,
        stderr_to_stdout: true
      )

    Path.join(String.trim(out), "workflow")
  end

  defp read_works(dir) do
    for file <- Path.wildcard(Path.join(dir, "*.json")),
        {:ok, %{} = work} <- [file |> File.read!() |> Jason.decode()],
        do: {Path.basename(file, ".json"), work}
  end

  defp conversation_names(dir) do
    dir
    |> Path.join("conversations/*.jsonl")
    |> Path.wildcard()
    |> Enum.map(&Path.basename(&1, ".jsonl"))
  end

  # A line cut short by a write in progress is skipped.
  defp read_lines(dir, name) do
    for line <- dir |> Path.join("conversations/#{name}.jsonl") |> File.stream!(),
        {:ok, %{} = decoded} <- [Jason.decode(line)],
        do: decoded
  end

  ## Works

  @doc "A work's step results, one per commit or tree it was at."
  @spec trees(map()) :: [map()]
  def trees(work), do: for({key, %{} = at} <- work, key =~ @tree, do: at)

  @doc "When a work's first commit was made: its earliest `by.at`, nil with none."
  @spec began(map()) :: String.t() | nil
  def began(work) do
    work
    |> trees()
    |> Enum.map(&get_in(&1, ["by", "at"]))
    |> Enum.reject(&is_nil/1)
    |> Enum.min(fn -> nil end)
  end

  @doc """
  How a work ended, one of `landed` (some promote promoted), `cancelled`,
  `stopped` or `open`, in that order: a work cancelled after landing landed.
  """
  @spec outcome(map()) :: String.t()
  def outcome(work) do
    cond do
      Enum.any?(trees(work), &match?(%{"promote" => %{"status" => "promoted"}}, &1)) -> "landed"
      Map.has_key?(work, "cancelled") -> "cancelled"
      Map.has_key?(work, "stopped") -> "stopped"
      true -> "open"
    end
  end

  @doc "A work's kind; `?` for a results file that kept no work."
  @spec kind(map()) :: String.t()
  def kind(work), do: get_in(work, ["work", "kind"]) || "?"

  @doc "One row per kind of work in `works` (`{id, results}` pairs), by kind."
  @spec kinds([{String.t(), map()}]) :: [map()]
  def kinds(works) do
    works
    |> Enum.map(&elem(&1, 1))
    |> Enum.group_by(&kind/1)
    |> Enum.sort()
    |> Enum.map(fn {kind, works} -> kind_row(kind, works) end)
  end

  defp kind_row(kind, works) do
    ended = Enum.frequencies_by(works, &outcome/1)
    landed = Enum.filter(works, &(outcome(&1) == "landed"))
    results = Enum.flat_map(works, &trees/1)

    ci =
      for %{"ci" => %{"verdict" => verdict}} <- results, verdict in ["green", "red"], do: verdict

    certify = for %{"certify" => %{"status" => status}} <- results, do: status

    %{
      "kind" => kind,
      "works" => length(works),
      "landed" => ended["landed"] || 0,
      "stopped" => ended["stopped"] || 0,
      "cancelled" => ended["cancelled"] || 0,
      "open" => ended["open"] || 0,
      # Over landed works only: what it took to land one.
      "commits_median" => median(Enum.map(landed, &commits/1)),
      "reviews_median" => median(Enum.map(landed, &reviews/1)),
      "gaps_median" => median(Enum.map(landed, &gaps/1)),
      # Over every work of the kind. A skipped CI ran nothing, so it is not a run.
      "ci_red" => Enum.count(ci, &(&1 == "red")),
      "ci_runs" => length(ci),
      "flaky" =>
        results |> Enum.map(&length(List.wrap(get_in(&1, ["ci", "flaky"])))) |> Enum.sum(),
      "certify_failed" => Enum.count(certify, &(&1 != "passed")),
      "certify_runs" => length(certify)
    }
    |> Map.merge(asked(kind, works))
  end

  defp asked(kind, works) when kind in @asked do
    %{
      "answer_rounds_median" => median(Enum.map(works, &length(answered_rounds(&1)))),
      "answered" =>
        works |> Enum.flat_map(&answered_rounds/1) |> Enum.map(&length/1) |> Enum.sum()
    }
  end

  defp asked(_kind, _works), do: %{"answer_rounds_median" => nil, "answered" => nil}

  @doc "Commits a work's agents made: its results that say `by` whom."
  @spec commits(map()) :: non_neg_integer()
  def commits(work), do: Enum.count(trees(work), &Map.has_key?(&1, "by"))

  @doc "How many times a work was reviewed."
  @spec reviews(map()) :: non_neg_integer()
  def reviews(work), do: Enum.count(trees(work), &Map.has_key?(&1, "review"))

  @doc "Gaps its reviewers named, over every review."
  @spec gaps(map()) :: non_neg_integer()
  def gaps(work) do
    work |> trees() |> Enum.map(&length(List.wrap(get_in(&1, ["review", "gaps"])))) |> Enum.sum()
  end

  @doc """
  The answers of each round a work's questions were answered in. Read from its
  `rounds`, which keeps every round; the `answers` step result is kept once a
  tree, so a second round at the same tree overwrites the first. With no
  `rounds`, from those results.
  """
  @spec answered_rounds(map()) :: [list()]
  def answered_rounds(%{"rounds" => [_ | _] = rounds}),
    do: for(%{"answers" => [_ | _] = answers} <- rounds, do: answers)

  def answered_rounds(work) do
    for %{"answers" => %{"answers" => [_ | _] = answers}} <- trees(work), do: answers
  end

  ## Runs

  @doc """
  The agent runs in one conversation's `lines`, in order. A run is a prompt
  and what follows it, to its closing. A prompt that comes before the run of
  the same work, step and role closed starts a new run, and leaves the earlier
  one `unclosed`; so does the end of the file.
  """
  @spec runs([map()]) :: [map()]
  def runs(lines) do
    {done, open} = Enum.reduce(lines, {[], %{}}, &take/2)
    Enum.reverse(done) ++ (open |> Map.values() |> Enum.sort_by(& &1["at"]))
  end

  defp take(%{"event" => "prompt"} = line, {done, open}) do
    key = who(line)
    done = if run = open[key], do: [run | done], else: done
    {done, Map.put(open, key, new_run(line))}
  end

  defp take(%{"event" => "closing", "payload" => payload} = line, {done, open}) do
    case Map.pop(open, who(line)) do
      {nil, open} ->
        {done, open}

      {run, open} ->
        said = if is_map(payload), do: payload, else: %{}
        {[%{run | "status" => said["status"] || "none", "turns" => said["turns"]} | done], open}
    end
  end

  defp take(line, {done, open}) do
    case open[who(line)] do
      nil -> {done, open}
      run -> {done, Map.put(open, who(line), count(run, line))}
    end
  end

  defp who(line), do: {line["work"], line["step"], line["role"]}

  defp new_run(line) do
    %{
      "work" => line["work"],
      "step" => line["step"] || line["role"] || "?",
      "at" => line["ts"],
      "nudged" =>
        is_binary(line["payload"]) and line["payload"] =~ Workflow.Run.uncommitted_note(),
      "status" => "unclosed",
      "turns" => nil,
      "tool_calls" => 0,
      "tool_results" => 0,
      "tool_errors" => 0
    }
  end

  defp count(run, %{"event" => "tool_start"}), do: Map.update!(run, "tool_calls", &(&1 + 1))

  defp count(run, %{"event" => "tool_result", "payload" => payload}) do
    blocks = for %{"type" => "tool_result"} = block <- content(payload), do: block

    %{
      run
      | "tool_results" => run["tool_results"] + length(blocks),
        "tool_errors" => run["tool_errors"] + Enum.count(blocks, &(&1["is_error"] == true))
    }
  end

  defp count(run, _line), do: run

  # A tool_result line's payload is the message ({role, content}); an older
  # shape may be the list of blocks itself.
  defp content(%{"content" => content}) when is_list(content), do: content
  defp content(blocks) when is_list(blocks), do: blocks
  defp content(_other), do: []

  @doc "One row per step (the role where a run has no step, as the manager's), by step."
  @spec steps([map()]) :: [map()]
  def steps(runs) do
    runs
    |> Enum.group_by(& &1["step"])
    |> Enum.sort()
    |> Enum.map(fn {step, runs} -> step_row(step, runs) end)
  end

  defp step_row(step, runs) do
    %{
      "step" => step,
      "runs" => length(runs),
      "turns_median" => runs |> Enum.map(& &1["turns"]) |> Enum.filter(&is_number/1) |> median(),
      "not_completed" =>
        runs |> Enum.reject(&(&1["status"] == "completed")) |> Enum.frequencies_by(& &1["status"]),
      "tool_calls_median" => median(Enum.map(runs, & &1["tool_calls"])),
      "tool_errors" => runs |> Enum.map(& &1["tool_errors"]) |> Enum.sum(),
      "tool_results" => runs |> Enum.map(& &1["tool_results"]) |> Enum.sum(),
      "nudged" => Enum.count(runs, & &1["nudged"])
    }
  end

  @doc "The middle of `numbers`, the mean of the middle two for an even count; nil for none."
  @spec median([number()]) :: number() | nil
  def median([]), do: nil

  def median(numbers) do
    sorted = Enum.sort(numbers)
    half = div(length(sorted), 2)

    if rem(length(sorted), 2) == 1,
      do: Enum.at(sorted, half),
      else: (Enum.at(sorted, half - 1) + Enum.at(sorted, half)) / 2
  end

  ## Printing

  @doc "The scorecard as a person reads it: two markdown tables and the transcript lines."
  @spec print(map()) :: String.t()
  def print(%{"projects" => projects}) do
    kinds =
      for project <- projects, row <- project["kinds"] do
        [
          project["project"],
          row["kind"],
          row["works"],
          row["landed"],
          row["stopped"],
          row["cancelled"]
        ] ++
          [row["open"], row["commits_median"], row["reviews_median"], row["gaps_median"]] ++
          [ratio(row["ci_red"], row["ci_runs"]), row["flaky"]] ++
          [ratio(row["certify_failed"], row["certify_runs"])] ++
          [row["answer_rounds_median"], row["answered"]]
      end

    steps =
      for project <- projects, row <- project["steps"] do
        [project["project"], row["step"], row["runs"], row["turns_median"]] ++
          [not_completed(row["not_completed"]), row["tool_calls_median"]] ++
          [ratio(row["tool_errors"], row["tool_results"]), row["nudged"]]
      end

    transcripts =
      for project <- projects,
          do:
            "#{project["project"]}: #{project["transcripts"]["had"]} of #{project["transcripts"]["of"]} works had a transcript"

    Enum.join(
      [
        "## Works by kind\n",
        table(
          ~w(project kind works landed stopped cancelled open) ++
            ["commits (med, landed)", "reviews (med, landed)", "gaps (med, landed)"] ++
            ["ci red/runs", "flaky", "certify failed/runs", "answer rounds (med)", "answered"],
          kinds
        ),
        "\n## Runs by step\n",
        table(
          ~w(project step runs) ++
            [
              "turns (med)",
              "not completed",
              "tool calls (med)",
              "tool errors/results",
              "uncommitted nudges"
            ],
          steps
        ),
        "" | transcripts
      ],
      "\n"
    )
  end

  defp table(header, rows) do
    line = fn cells -> "| " <> Enum.map_join(cells, " | ", &cell/1) <> " |" end

    Enum.join(
      [line.(header), line.(Enum.map(header, fn _ -> "---" end)) | Enum.map(rows, line)],
      "\n"
    )
  end

  defp cell(nil), do: "-"
  # An even count's median is a float; a whole one prints as the integer it is.
  defp cell(number) when is_float(number) and number == trunc(number), do: cell(trunc(number))
  defp cell(number) when is_float(number), do: :erlang.float_to_binary(number, decimals: 1)
  defp cell(other), do: to_string(other)

  defp ratio(_part, 0), do: nil
  defp ratio(part, whole), do: "#{part}/#{whole}"

  defp not_completed(by_status) when by_status == %{}, do: 0

  defp not_completed(by_status),
    do: Enum.map_join(Enum.sort(by_status), ", ", fn {status, n} -> "#{status} #{n}" end)
end
