defmodule Workflow.Eval.Triage do
  @moduledoc """
  One measured triage: the product manager, on the triage workflow's own brief
  and tools, sweeps a real project's issues against a stand-in for the issues
  server, which records every decision and writes nowhere else. Nothing is
  asserted: a run writes what happened (`mix workflow.eval.triage`).

  A scenario is a folder:

    * `project.json`: `"repo"` (a repository on this machine, or a URL),
      `"sha"` (the commit the project is taken at, history included) and
      `"issues"` (a glob in it of issue files, each `title`, `text`)
    * `request.md`: the work's text, as a triage work is handed it
    * `expect.json`: what is known of each issue (optional), an array of
      `id`, `kind`, `state`, `pinned_by`, `duplicate_of`; `score/2` reads it

  The stand-in speaks the issues client's tools by their own names
  (`mcp__issues__*`), refuses what the server refuses (no reason, an unknown
  story or criterion, a closed issue decided again), and ranks problem areas as
  the server does.
  """

  alias Workflow.Agents

  @model "claude-opus-5-5"
  @open ["incoming", "accepted"]
  @weights %{"criterion" => 2.0, "story" => 1.5, "tag" => 1.0, "none" => 0.5}

  @doc "Runs the scenario in `dir` once and answers what happened."
  @spec run(String.t(), keyword()) :: map()
  def run(dir, opts \\ []) do
    dir = Path.expand(dir)
    model = opts[:model] || @model
    project = dir |> Path.join("project.json") |> File.read!() |> Jason.decode!()
    request = File.read!(Path.join(dir, "request.md"))
    root = checkout(project)
    step = step(opts[:workflow] || "triage")
    system = Agents.system(step.agent)

    provider =
      {AlloyClaudeCode, %{model: model, workdir: root, env: [{"DISABLE_AUTO_COMPACT", "1"}]}}

    {:ok, server} = Agent.start_link(fn -> %{issues: issues(root, project), keys: keys(root)} end)
    {:ok, decided} = Agent.start_link(fn -> %{} end)
    {:ok, calls} = Agent.start_link(fn -> [] end)
    began = System.monotonic_time(:second)

    ended =
      turns(%{
        prompt: step.note <> "\n\n" <> request,
        step: step,
        system: system,
        provider: provider,
        root: root,
        server: server,
        decided: decided,
        calls: calls,
        said: [],
        session: nil,
        turn: 1
      })

    seconds = System.monotonic_time(:second) - began
    state = Agent.get(server, & &1)
    decision = Agent.get(decided, & &1)
    made = Agent.get(calls, &Enum.reverse/1)
    Enum.each([server, decided, calls], &Agent.stop/1)

    run = %{
      "scenario" => Path.basename(dir),
      "at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "loop" => git(File.cwd!(), ["rev-parse", "--short", "HEAD"]),
      "model" => model,
      "project" => Map.take(project, ["repo", "sha"]),
      "system" => system,
      "ended" => ended,
      "report" => decision["note"],
      "issues" =>
        state.issues |> Map.values() |> Enum.sort_by(& &1["id"]) |> Enum.map(&cited(&1, root)),
      "areas" => areas(state.issues),
      "calls" => made,
      "seconds" => seconds,
      "checkout" => root
    }

    Map.put(run, "score", score(run, expected(dir)))
  end

  @doc "One line a person reads: how the run ended and what it decided."
  @spec summary(map()) :: String.t()
  def summary(%{"score" => s} = run) do
    "#{run["scenario"]}: #{run["ended"]}, closed #{s["closed"]}, kept #{s["kept"]}, " <>
      "undecided #{s["undecided"]}, wrong closes #{length(s["wrong_closes"])}, " <>
      "wrong keeps #{length(s["wrong_keeps"])}, pinned closed #{length(s["pinned_closed"])}, " <>
      "ties #{inspect(s["ties"])}, missing paths cited #{s["missing_paths"]}, #{run["seconds"]}s"
  end

  @doc """
  What the run got right and wrong against what is known of each issue. An
  issue known `done` or `obsolete` should close; a `fault` or `flaky` one still
  or partly true should be kept; a duplicate may go either way so long as the
  one it duplicates is not closed as its duplicate too; anything else (a chore
  still to do, a question, an unknown) is the product manager's call and is
  counted, not marked.
  """
  @spec score(map(), [map()]) :: map()
  def score(%{"issues" => issues}, expected) do
    known = Map.new(expected, &{&1["id"], &1})
    closed = Enum.filter(issues, &(&1["status"] in ["dismissed", "resolved"]))
    kept = Enum.filter(issues, &(&1["status"] == "accepted" and &1["triage_notes"] != []))
    undecided = issues -- (closed ++ kept)

    want = fn issue -> wanted(known[issue["id"]]) end

    %{
      "closed" => length(closed),
      "kept" => length(kept),
      "undecided" => length(undecided),
      "wrong_closes" => for(i <- closed, want.(i) == "keep", do: i["id"]),
      "wrong_keeps" => for(i <- kept, want.(i) == "close", do: i["id"]),
      "pinned_closed" => for(i <- closed, known[i["id"]]["pinned_by"], do: i["id"]),
      "judgment" => %{
        "closed" => for(i <- closed, want.(i) == "either", do: i["id"]),
        "kept" => for(i <- kept, want.(i) == "either", do: i["id"])
      },
      "ties" => Enum.frequencies_by(kept, &tie/1),
      "missing_paths" => issues |> Enum.map(&length(&1["missing_paths"])) |> Enum.sum()
    }
  end

  defp wanted(nil), do: "either"
  defp wanted(%{"duplicate_of" => "" <> _}), do: "either"
  defp wanted(%{"state" => state}) when state in ["done", "obsolete"], do: "close"

  defp wanted(%{"kind" => kind, "state" => state})
       when kind in ["fault", "flaky"] and state in ["still_true", "partly"],
       do: "keep"

  defp wanted(_known), do: "either"

  defp tie(%{"criterion" => "" <> _}), do: "criterion"
  defp tie(%{"story" => "" <> _}), do: "story"
  defp tie(%{"tags" => [_ | _]}), do: "tag"
  defp tie(_issue), do: "none"

  defp expected(dir) do
    case File.read(Path.join(dir, "expect.json")) do
      {:ok, text} -> Jason.decode!(text)
      {:error, _none} -> []
    end
  end

  # One conversation until it decides; told again, twice at most, if a turn ends without.
  defp turns(state) do
    result =
      Alloy.run(
        state.prompt,
        [
          messages: state.said,
          context: %{bash_env: %{}},
          provider: Agents.resume(state.provider, state.session),
          tools:
            Agents.tools(state.step.agent) ++
              Agents.decide(state.step.agent, state.decided) ++ tools(state.server),
          working_directory: state.root,
          system_prompt: state.system,
          until_tool: "decide",
          max_retries: 0,
          max_turns: 400,
          on_event: fn
            %{event: :tool_start, payload: %{name: name, input: input}} ->
              Agent.update(
                state.calls,
                &[%{"turn" => state.turn, "name" => name, "input" => brief(input)} | &1]
              )

            _other ->
              :ok
          end
        ] ++ Agents.window(state.provider)
      )

    decision = Agent.get(state.decided, & &1)

    case result do
      {:error, failed} ->
        "errored: #{inspect(failed[:error] || failed, limit: 20)}"

      _ran when is_map_key(decision, "status") ->
        if decision["status"] == "pass", do: "passed", else: "failed: #{decision["note"]}"

      _ran when state.turn >= 3 ->
        "stalled: three turns with no decision"

      {_status, ran} ->
        turns(%{
          state
          | prompt:
              "You ended your turn without calling `decide`. Finish the issues that have no decision, then call it.",
            said: Map.get(ran, :messages, state.said),
            session: Agents.session(ran),
            turn: state.turn + 1
        })
    end
  end

  # -- The stand-in for the issues server --------------------------------------

  @doc false
  def tools(server) do
    for {name, description, properties, required} <- [
          {"list_issues",
           "List the project's issues, optionally by status, severity or tag. With no status, only open issues (incoming and accepted). Rows have id, title, severity, status, category, tags, story and criterion, no description: use get_issue. At most 50 rows unless `all`.",
           %{
             status: %{type: "string"},
             severity: %{type: "string"},
             tag: %{type: "string"},
             all: %{type: "boolean"}
           }, []},
          {"get_issue", "Get one issue by id.", %{id: %{type: "string"}}, ["id"]},
          {"triage_issue",
           "Accept, dismiss or resolve an issue, always with the reason. Accepting can set a category (bug, requirements_change, dependency; a dependency names the tool in tags), tags, and what it breaks: `criterion` (a scenario's id in a story file, which ties its story too) or `story` (a story file's id). An issue already accepted can be accepted again, to tie or tag it. Refused with no reason, or a story or criterion the project does not have.",
           %{
             id: %{type: "string"},
             status: %{type: "string", enum: ["accepted", "dismissed", "resolved"]},
             reason: %{type: "string"},
             category: %{type: "string", enum: ["bug", "requirements_change", "dependency"]},
             tags: %{type: "array", items: %{type: "string"}},
             story: %{type: "string", description: "the `id` at the top of the story's file"},
             criterion: %{
               type: "string",
               description: "the scenario's id as the story file writes it"
             }
           }, ["id", "status", "reason"]},
          {"add_triage_note",
           "Note what triage did to an issue and why, without changing its status.",
           %{id: %{type: "string"}, action: %{type: "string"}, reason: %{type: "string"}},
           ["id", "action", "reason"]},
          {"close_tag",
           "Close every open issue carrying a tag with one decision, given as the reason.",
           %{tag: %{type: "string"}, reason: %{type: "string"}}, ["tag", "reason"]},
          {"problem_areas", "The open backlog ranked as problem areas, heaviest first.", %{}, []}
        ] do
      Alloy.Tool.inline(
        name: "mcp__issues__" <> name,
        description: description,
        input_schema: %{type: "object", properties: properties, required: required},
        execute: fn input, _context ->
          case Agent.get_and_update(server, &call(name, input, &1)) do
            {:ok, answer} -> {:ok, Jason.encode!(answer)}
            {:error, message} -> {:error, message}
          end
        end
      )
    end
  end

  @row ~w(id title severity status category tags story criterion)

  defp call("list_issues", input, state) do
    statuses = if input["status"], do: [input["status"]], else: @open

    rows =
      state.issues
      |> Map.values()
      |> Enum.filter(&(&1["status"] in statuses))
      |> Enum.filter(&(is_nil(input["severity"]) or &1["severity"] == input["severity"]))
      |> Enum.filter(&(is_nil(input["tag"]) or input["tag"] in &1["tags"]))
      |> Enum.sort_by(& &1["id"])
      |> Enum.map(&Map.take(&1, @row))

    {shown, more} = if input["all"], do: {rows, []}, else: Enum.split(rows, 50)
    {{:ok, %{"data" => shown, "more" => length(more)}}, state}
  end

  defp call("get_issue", %{"id" => id}, state) do
    case state.issues[id] do
      nil -> {{:error, "HTTP 404: Issue not found"}, state}
      issue -> {{:ok, %{"data" => issue}}, state}
    end
  end

  defp call("problem_areas", _input, state), do: {{:ok, %{"data" => areas(state.issues)}}, state}

  defp call("close_tag", %{"tag" => tag} = input, state) do
    reason = text(input["reason"])
    open = for {id, i} <- state.issues, i["status"] in @open, tag in i["tags"], do: id

    if reason do
      issues =
        Enum.reduce(
          open,
          state.issues,
          &Map.update!(&2, &1, fn i -> closed(i, "dismissed", reason) end)
        )

      {{:ok, %{"data" => Enum.map(open, &Map.take(issues[&1], @row))}}, %{state | issues: issues}}
    else
      {{:error, "A reason is required to close a tag"}, state}
    end
  end

  defp call("add_triage_note", %{"id" => id} = input, state) do
    with %{} = issue <- state.issues[id] || {:error, "HTTP 404: Issue not found"},
         "" <> reason <-
           text(input["reason"]) || {:error, "A reason is required for a triage note"},
         "" <> action <-
           text(input["action"]) || {:error, "An action is required for a triage note"} do
      issue = noted(issue, action, reason)
      {{:ok, %{"data" => issue}}, put_in(state.issues[id], issue)}
    else
      {:error, message} -> {{:error, message}, state}
    end
  end

  defp call("triage_issue", %{"id" => id, "status" => status} = input, state) do
    with %{} = issue <- state.issues[id] || {:error, "HTTP 404: Issue not found"},
         "" <> reason <-
           text(input["reason"]) || {:error, "A reason is required to triage an issue"},
         :ok <- transition(issue["status"], status),
         {:ok, tie} <- tie(input, state.keys),
         :ok <- tagged(input) do
      issue =
        if status == "accepted" do
          issue
          |> Map.merge(tie)
          |> Map.merge(Map.take(input, ["category", "tags"]))
          |> Map.put("status", "accepted")
          |> noted("accepted", reason)
        else
          closed(issue, status, reason)
        end

      {{:ok, %{"data" => issue}}, put_in(state.issues[id], issue)}
    else
      {:error, message} -> {{:error, message}, state}
    end
  end

  defp call(_name, _input, state), do: {{:error, "missing or invalid arguments"}, state}

  defp transition(from, to)
       when from in ["incoming", "accepted"] and to in ["accepted", "dismissed"],
       do: :ok

  defp transition("accepted", "resolved"), do: :ok

  defp transition(from, to),
    do: {:error, ~s(HTTP 422: {"errors":{"status":["cannot transition from #{from} to #{to}"]}})}

  # A criterion ties its story too, as the server does.
  defp tie(input, keys) do
    criterion = text(input["criterion"])
    story = text(input["story"])

    cond do
      criterion && !is_map_key(keys.criteria, criterion) ->
        {:error, ~s(HTTP 422: {"error":"no criterion #{criterion} in this project"})}

      story && story not in keys.stories ->
        {:error, ~s(HTTP 404: {"error":"no story #{story} in this project"})}

      criterion ->
        {:ok, %{"criterion" => criterion, "story" => story || keys.criteria[criterion]}}

      story ->
        {:ok, %{"story" => story}}

      true ->
        {:ok, %{}}
    end
  end

  defp tagged(%{"category" => "dependency"} = input) do
    if List.wrap(input["tags"]) == [],
      do:
        {:error,
         ~s(HTTP 422: {"errors":{"tags":["must name the tool when category is :dependency"]}})},
      else: :ok
  end

  defp tagged(_input), do: :ok

  defp closed(issue, status, reason),
    do: issue |> Map.merge(%{"status" => status, "resolution" => reason}) |> noted(status, reason)

  defp noted(issue, action, reason) do
    note = %{
      "action" => action,
      "reason" => reason,
      "at" => DateTime.utc_now() |> DateTime.to_iso8601()
    }

    Map.update!(issue, "triage_notes", &(&1 ++ [note]))
  end

  defp text("" <> said) do
    case String.trim(said) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp text(_other), do: nil

  # The server's ranking: each open issue once, in its most specific area.
  defp areas(issues) do
    issues
    |> Map.values()
    |> Enum.filter(&(&1["status"] in @open))
    |> Enum.group_by(fn
      %{"criterion" => "" <> key} -> {"criterion", key}
      %{"story" => "" <> key} -> {"story", key}
      %{"tags" => [tag | _]} -> {"tag", tag}
      %{"id" => id} -> {"none", id}
    end)
    |> Enum.map(fn {{kind, key}, members} ->
      %{
        "kind" => kind,
        "name" => key,
        "count" => length(members),
        "weight" => length(members) * @weights[kind],
        "issue_ids" => Enum.map(members, & &1["id"])
      }
    end)
    |> Enum.sort_by(&{-&1["weight"], -&1["count"], &1["name"]})
  end

  # -- The project -------------------------------------------------------------

  # The whole project at the scenario's commit, history included, in a clone of
  # its own: nothing the run does reaches the repository it was taken from.
  defp checkout(%{"repo" => repo, "sha" => sha}) do
    root =
      Path.join(
        System.tmp_dir!(),
        # Runs started together are separate OS processes: only random bytes keep them apart.
        "workflow-eval-triage-#{Base.url_encode64(:crypto.strong_rand_bytes(6), padding: false)}"
      )

    {_, 0} =
      System.cmd("git", ["clone", "-q", "--no-hardlinks", repo, root], stderr_to_stdout: true)

    # Every ref the repository holds, as the loop's main copy has them: a fix that
    # landed from another branch is found by `git log --all`.
    git(root, ["fetch", "-q", "origin", "+refs/*:refs/remotes/source/*"])
    git(root, ["checkout", "-q", "-B", "main", sha])
    root
  end

  defp issues(root, %{"issues" => glob}) do
    for path <- root |> Path.join(glob) |> Path.wildcard() |> Enum.sort(), into: %{} do
      read = path |> File.read!() |> Workflow.StoryFile.read()
      id = read["id"] || Path.basename(path, Path.extname(path))

      {id,
       %{
         "id" => id,
         "title" => read["title"],
         "description" => read["text"],
         "severity" => read["severity"] || "medium",
         "status" => "incoming",
         "category" => nil,
         "tags" => [],
         "story" => nil,
         "criterion" => nil,
         "resolution" => nil,
         "source" => "issue file",
         "triage_notes" => []
       }}
    end
  end

  # Each story file's own id, and each scenario's id with its story's: what the
  # server holds after it syncs the files.
  defp keys(root) do
    files = Path.wildcard(Path.join(root, ".code_my_spec/stories/*.yml"))

    Enum.reduce(files, %{stories: [], criteria: %{}}, fn path, keys ->
      text = File.read!(path)

      case Regex.run(~r/^id:\s*"?([^"\s]+)"?\s*$/m, text) do
        [_, story] ->
          scenarios = Regex.scan(~r/^\s{6,}(?:-\s+)?id:\s*"?([^"\s]+)"?\s*$/m, text)

          %{
            stories: [story | keys.stories],
            criteria:
              Enum.reduce(scenarios, keys.criteria, fn [_, id], all ->
                Map.put_new(all, id, story)
              end)
          }

        nil ->
          keys
      end
    end)
  end

  # The paths a decision's reason cites that the project does not have: a reason
  # may rightly name a file that is gone, so this is counted, not held against it.
  defp cited(issue, root) do
    reason = issue["triage_notes"] |> Enum.map_join(" ", & &1["reason"])

    missing =
      ~r{(?:lib|test|priv|config|assets|issues|\.code_my_spec)/[\w/.\-]+\.\w+}
      |> Regex.scan(reason)
      |> List.flatten()
      |> Enum.uniq()
      |> Enum.reject(&File.exists?(Path.join(root, &1)))

    Map.put(issue, "missing_paths", missing)
  end

  defp step(name) do
    file =
      if String.ends_with?(name, ".json"),
        do: Path.expand(name),
        else: Path.join(Workflow.Workflows.dir(), name <> ".json")

    {:ok, %{steps: steps}} = Workflow.Workflows.load_file(file)
    Enum.find(steps, &is_map_key(&1, :agent))
  end

  defp git(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(out)
  end

  defp brief(input) when is_map(input) do
    Map.new(input, fn
      {key, "" <> value} when byte_size(value) > 600 -> {key, String.slice(value, 0, 600) <> "…"}
      pair -> pair
    end)
  end

  defp brief(input), do: input
end
