defmodule Mix.Tasks.Workflow.Eval.Triage do
  @moduledoc """
  Measures a triage: runs the product manager's sweep over a scenario's project
  and issues (`Workflow.Eval.Triage`) against a stand-in for the issues server,
  and writes each run beside the scenario, as `runs/<n>.json`. It calls a real
  model on this machine's `claude` login, changes nothing outside a throwaway
  clone, and asserts nothing.

      mix workflow.eval.triage path/to/scenario
      mix workflow.eval.triage path/to/scenario --runs 3
      mix workflow.eval.triage path/to/scenario --workflow path/to/triage.json
  """
  @shortdoc "Measures a triage sweep over a real project's issues"

  use Mix.Task

  @impl true
  def run(args) do
    {opts, [dir | _], _} =
      OptionParser.parse(args, strict: [runs: :integer, model: :string, workflow: :string])

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:alloy)
    {:ok, _} = Application.ensure_all_started(:alloy_claude_code)
    {:ok, _} = Application.ensure_all_started(:jason)

    runs = Path.join(dir, "runs")
    File.mkdir_p!(runs)

    had =
      runs
      |> Path.join("*.json")
      |> Path.wildcard()
      |> Enum.map(&(&1 |> Path.basename(".json") |> String.to_integer()))
      |> Enum.max(fn -> 0 end)

    for n <- 1..(opts[:runs] || 1) do
      run = dir |> Workflow.Eval.Triage.run(opts) |> Map.put("run", had + n)
      path = Path.join(runs, "#{had + n}.json")
      File.write!(path, Jason.encode_to_iodata!(run, pretty: true))
      Mix.shell().info("#{Workflow.Eval.Triage.summary(run)}\n  #{path}\n  #{run["checkout"]}")
    end
  end
end
