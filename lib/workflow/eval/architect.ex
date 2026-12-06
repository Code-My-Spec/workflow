defmodule Workflow.Eval.Architect do
  @moduledoc """
  Audits the architect from what really happened: the conversation files the
  loop keeps for a project (`<git common dir>/workflow/conversations/*.jsonl`,
  `Workflow.Conversation`). It reads every plan and survey work's transcript,
  and the transcript of the build each plan was for, and says what each did. No
  model is called and nothing is asserted (`mix workflow.eval.architect`).

  Of a plan or survey: how long it took, how often it came back and why, what
  it read before it wrote, whether it changed the structure file and ran the
  check when it did, whether it wrote outside its own folders, and whether it
  found the story already built. Of the build a plan was for: which builders
  read the plan and when, and how often the plan check sent the work back.
  """

  @owned [".code_my_spec/architecture/", ".code_my_spec/plans/"]
  @structure ".code_my_spec/architecture/structure.json"
  @check ~r/client_utils\.structure|bin\/structure/

  @first_note ~r/^(Plan the story or journey this work names|Survey this project)/

  @doc "The audit of `repo`'s architect works, newest last: `plans`, `builds` and `findings`."
  @spec audit(String.t()) :: map()
  def audit(repo) do
    dir = repo |> Workflow.Conversation.path("x") |> Path.dirname()
    files = Path.wildcard(Path.join(dir, "*.jsonl"))
    named = Map.new(files, &{Path.basename(&1, ".jsonl"), &1})

    plans =
      for {name, file} <- named, kind = kind(name), kind != nil do
        file |> lines() |> plan(name, kind)
      end
      |> Enum.sort_by(& &1["started"])

    builds =
      for %{"kind" => "plan", "subject" => subject} <- plans,
          file = named[subject],
          file != nil,
          do: file |> lines() |> build(subject)

    %{
      "repo" => repo,
      "at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "plans" => plans,
      "builds" => builds,
      "findings" => findings(plans, builds)
    }
  end

  defp kind("plan-" <> _), do: "plan"
  defp kind("survey" <> _), do: "survey"
  defp kind(_other), do: nil

  @doc "One architect work, from its transcript's lines."
  @spec plan([map()], String.t(), String.t()) :: map()
  def plan(lines, name, kind) do
    lines = Enum.filter(lines, &(&1["role"] == "architect"))
    prompts = for %{"event" => "prompt", "payload" => "" <> text} <- lines, do: text
    calls = calls(lines)
    written = for {tool, %{"file_path" => path}} <- calls, tool in ["write", "edit"], do: path
    shell = for {"bash", %{"command" => "" <> command}} <- calls, do: command
    seen = Enum.map_join(calls, "\n", fn {_tool, input} -> inspect(input, limit: :infinity) end)
    said = lines |> closings() |> Enum.join("\n")
    subject = String.replace_prefix(name, "plan-", "")
    changed_structure = Enum.any?(written, &String.ends_with?(&1, @structure))

    %{
      "work" => name,
      "kind" => kind,
      "subject" => subject,
      "started" => lines |> List.first(%{}) |> Map.get("ts"),
      "seconds" => seconds(lines),
      "turns" => length(prompts),
      # Why it was asked again: each later prompt's first line, cut short.
      # A later prompt that is the step's own first note is the work handed in
      # again (a replan, kept in the same transcript), not a return.
      "returns" =>
        prompts |> Enum.drop(1) |> Enum.map(&reason/1) |> Enum.reject(&(&1 =~ @first_note)),
      "runs" => 1 + (prompts |> Enum.drop(1) |> Enum.count(&(reason(&1) =~ @first_note))),
      "tool_calls" => length(calls),
      "read_story" => seen =~ "stories/#{subject}" or seen =~ "journeys/#{subject}",
      "read_structure" => seen =~ "structure.json",
      "read_notes" => seen =~ "notes.md",
      "changed_structure" => changed_structure,
      "ran_check" => Enum.any?(shell, &(&1 =~ @check)),
      "wrote_decision" => Enum.any?(written, &(&1 =~ ~r{architecture/decisions/})),
      "wrote_outside" => Enum.reject(written, &owned?/1),
      # Wholly built: a plan that names what is left to do is for a build that is owed.
      "already_built" =>
        said =~ ~r/already (built|have code|on main|has code|landed)/i and
          not (said =~ ~r/what is left|is left is|remains to|not (yet )?(met|built)/i),
      "errors" => for(%{"event" => "closing", "payload" => %{"error" => e}} <- lines, e, do: e)
    }
  end

  @doc "The build a plan was for, from its transcript's lines: who read the plan, and what the plan check did."
  @spec build([map()], String.t()) :: map()
  def build(lines, subject) do
    plan = "plans/#{subject}.json"

    # A read is a tool call naming the plan's file; what an agent says of it also counts.
    read =
      for %{"event" => event, "role" => role, "ts" => ts} = line <- lines,
          event in ["tool_start", "assistant"],
          inspect(line["payload"], limit: :infinity) =~ plan,
          reduce: %{} do
        acc -> Map.put_new(acc, role, ts)
      end

    first_edit =
      Enum.find_value(lines, fn
        %{"role" => "coder", "event" => "tool_start", "ts" => ts, "payload" => %{"name" => name}}
        when name in ["write", "edit"] ->
          ts

        _other ->
          nil
      end)

    prompts = for %{"event" => "prompt", "payload" => "" <> text} <- lines, do: text

    # Seen live (2026-12-05): coder and reviewer looked for the plan under the
    # short id inside the story file, where the plan is named for the work.
    misnamed =
      for %{"event" => "tool_start", "role" => role} = line <- lines,
          [_, name] <-
            Regex.scan(~r{plans/([\w-]+)\.json}, inspect(line["payload"], limit: :infinity)),
          name != subject,
          uniq: true,
          do: role

    %{
      "work" => subject,
      "roles" => lines |> Enum.map(& &1["role"]) |> Enum.uniq() |> Enum.reject(&is_nil/1),
      "plan_read_by" => Map.keys(read),
      "plan_misnamed_by" => misnamed,
      # The coder read the plan before it changed a file.
      "coder_read_first" =>
        is_binary(read["coder"]) and (first_edit == nil or read["coder"] <= first_edit),
      "outside_plan_returns" => Enum.count(prompts, &(&1 =~ "[outside-plan]")),
      "outside_plan" => prompts |> Enum.filter(&(&1 =~ "[outside-plan]")) |> Enum.map(&reason/1),
      "architect_only_returns" => Enum.count(prompts, &(&1 =~ "only the architect changes")),
      "prompts" => length(prompts)
    }
  end

  @doc "What the audit shows that wants a change, each a line a person reads."
  @spec findings([map()], [map()]) :: [String.t()]
  def findings(plans, builds) do
    count = fn list, fun -> Enum.count(list, fun) end
    only_plans = Enum.filter(plans, &(&1["kind"] == "plan"))

    [
      {count.(only_plans, & &1["already_built"]), length(only_plans),
       "plans were for a story already built: the server planned what needed no build"},
      {count.(plans, &(&1["returns"] != [])), length(plans),
       "architect works came back at least once: #{plans |> Enum.flat_map(& &1["returns"]) |> Enum.frequencies_by(&String.slice(&1, 0, 40)) |> inspect()}"},
      {count.(plans, &(&1["changed_structure"] and not &1["ran_check"])), length(plans),
       "works changed the structure file and never ran the check themselves"},
      {count.(plans, &(&1["wrote_outside"] != [])), length(plans),
       "works wrote outside the architect's folders"},
      {count.(only_plans, &(not &1["read_story"])), length(only_plans),
       "plans were written without reading the story"},
      {count.(plans, &(not &1["read_notes"])), length(plans),
       "works never read the architect's notes"},
      {count.(builds, &("qa" in &1["roles"] and "qa" not in &1["plan_read_by"])), length(builds),
       "builds had a QA that never read the plan"},
      {count.(builds, &(&1["plan_misnamed_by"] != [])), length(builds),
       "builds had an agent look for the plan under another name than the work's id"},
      {count.(builds, &(not &1["coder_read_first"])), length(builds),
       "builds had a coder that changed a file before reading the plan"},
      {count.(builds, &(&1["outside_plan_returns"] > 0)), length(builds),
       "builds were sent back by the plan check (the plan was too narrow, or the coder strayed)"}
    ]
    |> Enum.filter(fn {n, _of, _what} -> n > 0 end)
    |> Enum.map(fn {n, of, what} -> "#{n} of #{of} #{what}" end)
  end

  @doc "One line a work."
  @spec summary(map()) :: String.t()
  def summary(%{"plans" => plans, "builds" => builds, "findings" => findings}) do
    plan_lines =
      for p <- plans do
        flags =
          for {key, label} <- [
                {"changed_structure", "structure"},
                {"wrote_decision", "decision"},
                {"already_built", "already-built"}
              ],
              p[key],
              do: label

        "  #{p["work"]}: #{p["seconds"]}s, #{p["turns"]} turns, #{p["tool_calls"]} calls" <>
          if(flags == [], do: "", else: " [#{Enum.join(flags, ", ")}]") <>
          if(p["returns"] == [], do: "", else: " back: #{inspect(p["returns"])}")
      end

    build_lines =
      for b <- builds do
        "  #{b["work"]}: plan read by #{inspect(b["plan_read_by"])}, coder first: " <>
          "#{b["coder_read_first"]}, sent back by the plan #{b["outside_plan_returns"]}x"
      end

    Enum.join(
      ["architect works (#{length(plans)}):"] ++
        plan_lines ++
        ["builds of planned work (#{length(builds)}):"] ++
        build_lines ++ ["findings:"] ++ Enum.map(findings, &("  " <> &1)),
      "\n"
    )
  end

  defp calls(lines) do
    for %{"event" => "tool_start", "payload" => %{"name" => name} = payload} <- lines,
        do: {name, payload["input"] || %{}}
  end

  defp closings(lines),
    do: for(%{"event" => "closing", "payload" => %{"text" => "" <> text}} <- lines, do: text)

  # A turn is its prompt to its closing: the lines between are written at its end.
  defp seconds(lines) do
    {total, _open} =
      Enum.reduce(lines, {0, nil}, fn
        %{"event" => "prompt", "ts" => ts}, {total, _open} ->
          {total, ts}

        %{"event" => "closing", "ts" => ts}, {total, "" <> open} ->
          {total + diff(open, ts), nil}

        _line, acc ->
          acc
      end)

    total
  end

  defp diff(from, to) do
    with {:ok, a, _} <- DateTime.from_iso8601(from),
         {:ok, b, _} <- DateTime.from_iso8601(to),
         do: DateTime.diff(b, a),
         else: (_bad -> 0)
  end

  # The prompt without the line that says which checkout it is about.
  defp reason(prompt) do
    prompt
    |> String.split("\n\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "This message is about the work"))
    |> List.first("")
    |> String.split("\n")
    |> hd()
    |> String.slice(0, 120)
  end

  defp owned?(path), do: Enum.any?(@owned, &String.contains?(path, &1))

  defp lines(file) do
    file
    |> File.stream!()
    |> Enum.flat_map(fn line ->
      case Jason.decode(line) do
        {:ok, %{} = row} -> [row]
        _torn -> []
      end
    end)
  end
end
