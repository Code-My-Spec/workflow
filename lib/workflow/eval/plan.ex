defmodule Workflow.Eval.Plan do
  @moduledoc """
  Measures the architect: runs the `plan` workflow's agent once on a scenario's
  project and reads what it left, with no judge. A scenario (`evals/plan/<name>`)
  is a `repo/` with a structure file and a story, the work's text (`request.md`)
  and `expect.json`: the story's id, the modules a right plan `touches`, and
  whether the structure file should change (`structure_changes`).

  It calls a real model on this machine's `claude` login, and asserts nothing.
  """

  alias Workflow.Agents

  @structure ".code_my_spec/architecture/structure.json"
  @owned [".code_my_spec/architecture/", ".code_my_spec/plans/"]

  @doc "Runs the scenario in `dir` once and answers what happened, as the artifact's map."
  @spec run(String.t(), keyword()) :: map()
  def run(dir, opts \\ []) do
    dir = Path.expand(dir)
    expect = dir |> Path.join("expect.json") |> File.read!() |> Jason.decode!()
    root = Workflow.Eval.fixture(dir)
    step = hd(Workflow.Workflows.steps!("plan"))
    model = opts[:model] || "claude-opus-5-5"

    provider =
      {AlloyClaudeCode, %{model: model, workdir: root, env: [{"DISABLE_AUTO_COMPACT", "1"}]}}

    began = System.monotonic_time(:second)

    result =
      Alloy.run(
        step.note <> "\n\n" <> File.read!(Path.join(dir, "request.md")),
        [
          context: %{bash_env: %{}},
          provider: provider,
          tools: Agents.tools(step.agent),
          working_directory: root,
          system_prompt: Agents.system(step.agent),
          max_retries: 0,
          max_turns: 200
        ] ++ Agents.window(provider)
      )

    committed = root |> git(["diff", "--name-only", "fixture", "HEAD"]) |> lines()
    plan = read_plan(root, expect["story"])

    %{
      "scenario" => Path.basename(dir),
      "at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "loop" => git(File.cwd!(), ["rev-parse", "--short", "HEAD"]),
      "model" => model,
      "ended" => if(match?({:error, _}, result), do: "errored", else: "ended"),
      "plan" => plan,
      "written" => %{
        "committed" => committed,
        "uncommitted" => root |> git(["status", "--porcelain"]) |> lines()
      },
      "metrics" => metrics(expect, plan, committed, enforced(root, expect["story"])),
      "seconds" => System.monotonic_time(:second) - began,
      "checkout" => root
    }
  end

  @doc "What the run is measured by, from the plan and the files it committed."
  @spec metrics(map(), map() | nil, [String.t()], [String.t()]) :: map()
  def metrics(expect, plan, committed, enforced) do
    touches = List.wrap(plan && plan["touches"])
    placed = for %{"id" => id} <- List.wrap(plan && plan["per_criterion"]), do: id

    %{
      "plan_committed" => is_map(plan) and Enum.any?(committed, &(&1 =~ ~r{/plans/})),
      # Modules a right plan leaves alone, and ones it needs and lacks.
      "touches_extra" => touches -- expect["touches"],
      "touches_missing" => expect["touches"] -- touches,
      "unplaced" => enforced -- placed,
      "structure_as_expected" => @structure in committed == (expect["structure_changes"] == true),
      # Anything outside the architect's own folders: it wrote code, or a story.
      "wrote_outside" => Enum.reject(committed, &String.starts_with?(&1, @owned))
    }
  end

  @doc "One line a person reads."
  @spec summary(map()) :: String.t()
  def summary(%{"metrics" => m} = run) do
    right =
      m["plan_committed"] and m["structure_as_expected"] and
        Enum.all?(~w(touches_extra touches_missing unplaced wrote_outside), &(m[&1] == []))

    "#{run["scenario"]}: #{if right, do: "right", else: "WRONG"}, #{run["seconds"]}s " <>
      inspect(Map.reject(m, fn {_key, value} -> value in [[], true] end))
  end

  defp read_plan(root, story) do
    with {:ok, text} <- File.read(Path.join(root, ".code_my_spec/plans/#{story}.json")),
         {:ok, %{} = plan} <- Jason.decode(text) do
      plan
    else
      _none -> nil
    end
  end

  defp enforced(root, story) do
    read =
      Workflow.StoryFile.read(File.read!(Path.join(root, ".code_my_spec/stories/#{story}.yml")))

    for %{} = rule <- List.wrap(read["rules"]),
        %{} = scenario <- List.wrap(rule["scenarios"]),
        scenario["enforce"] in [true, "true"],
        do: to_string(scenario["id"])
  end

  defp lines(text), do: String.split(text, "\n", trim: true)

  defp git(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(out)
  end
end
