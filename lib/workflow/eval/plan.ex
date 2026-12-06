defmodule Workflow.Eval.Plan do
  @moduledoc """
  Measures the architect: runs the `plan` workflow's agent once on a scenario's
  project and reads what it left, with no judge. A scenario (`evals/plan/<name>`)
  is a `repo/` with a structure file and a story (or `project.json`, naming a
  real project's repository and the commit to plan at), the work's text
  (`request.md`) and `expect.json`: the story's id, the modules a right plan
  `touches` (and, where more than one design is right, the modules it
  `may_touch` besides), and whether the structure file should change
  (`structure_changes`, not judged when absent).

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
    project = project(dir)
    root = if project, do: checkout(project), else: Workflow.Eval.fixture(dir)
    skills = skills(project, root)
    step = hd(Workflow.Workflows.steps!("plan"))
    model = opts[:model] || "claude-opus-5-5"

    provider =
      {AlloyClaudeCode, %{model: model, workdir: root, env: [{"DISABLE_AUTO_COMPACT", "1"}]}}

    began = System.monotonic_time(:second)

    result =
      Alloy.run(
        step.note <> "\n\n" <> File.read!(Path.join(dir, "request.md")),
        [
          context: %{bash_env: plugin_env(root)},
          provider: provider,
          tools: Agents.tools(step.agent),
          working_directory: root,
          system_prompt: Agents.system(step.agent, skills),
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
      "touches_extra" => (touches -- expect["touches"]) -- List.wrap(expect["may_touch"]),
      "touches_missing" => expect["touches"] -- touches,
      "unplaced" => enforced -- placed,
      # Not judged where the scenario does not say (a real project's plan may go either way).
      "structure_as_expected" =>
        not is_map_key(expect, "structure_changes") or
          @structure in committed == (expect["structure_changes"] == true),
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

  # A scenario of a real project names it in `project.json`: `"repo"` (a
  # repository on this machine, or a URL), `"sha"` (the commit the plan is
  # written at) and `"skills"` (the architect's skill folders, against the
  # checkout unless absolute).
  defp project(dir) do
    case File.read(Path.join(dir, "project.json")) do
      {:ok, text} -> Jason.decode!(text)
      {:error, _none} -> nil
    end
  end

  defp checkout(%{"repo" => repo, "sha" => sha}) do
    root =
      Path.join(
        System.tmp_dir!(),
        "workflow-eval-plan-#{Base.url_encode64(:crypto.strong_rand_bytes(6), padding: false)}"
      )

    {_, 0} =
      System.cmd("git", ["clone", "-q", "--no-hardlinks", repo, root], stderr_to_stdout: true)

    git(root, ["fetch", "-q", "origin", "+refs/*:refs/remotes/source/*"])
    git(root, ["checkout", "-q", "-B", "main", sha])
    git(root, ["tag", "-f", "fixture"])
    root
  end

  defp skills(%{"skills" => folders}, root) when is_list(folders) do
    {:ok, found} = Workflow.Skills.find(Enum.map(folders, &Path.expand(&1, root)), root)
    Workflow.Skills.brief(found)
  end

  defp skills(_project, _root), do: ""

  # What the loop gives the architect's shell of the project's own plugins.
  defp plugin_env(root) do
    core = Path.join(root, "plugins/core")

    if File.dir?(core),
      do: %{"CODEMYSPEC_PLUGIN_CORE" => core, "CODEMYSPEC_PLUGIN" => core},
      else: %{}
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
