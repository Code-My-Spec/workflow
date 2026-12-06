defmodule Mix.Tasks.Workflow.Eval do
  @moduledoc """
  Measures an interview: runs the product manager against a scenario's scripted
  person (`Workflow.Eval`) and writes each run beside the scenario, as
  `runs/<n>.json`. It calls real models on this machine's `claude` login, and
  asserts nothing. The product manager and the judge run on Opus, the product manager's own model, unless `--model`
  names another; the person and the chat on Sonnet.

      mix workflow.eval evals/interview/tool-library
      mix workflow.eval evals/interview/tool-library --runs 10
      mix workflow.eval path/to/scenario --model claude-sonnet-5-5 --workflow interview
      mix workflow.eval path/to/scenario --chat path/to/the/chat/skill/SKILL.md

  A scenario with an `expect.json` measures the architect instead
  (`Workflow.Eval.Plan`), with no judge:

      mix workflow.eval evals/plan/unpaid-total --runs 5
  """
  @shortdoc "Measures an interview against a scripted person"

  use Mix.Task

  @impl true
  def run(args) do
    {opts, [dir | _], _} =
      OptionParser.parse(args,
        strict: [
          runs: :integer,
          model: :string,
          judge_model: :string,
          person_model: :string,
          chat: :string,
          chat_model: :string,
          workflow: :string
        ]
      )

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
      # A scenario with an `expect.json` measures the architect's plan instead.
      eval =
        if File.exists?(Path.join(dir, "expect.json")),
          do: Workflow.Eval.Plan,
          else: Workflow.Eval

      run = dir |> eval.run(opts) |> Map.put("run", had + n)
      path = Path.join(runs, "#{had + n}.json")
      File.write!(path, Jason.encode_to_iodata!(run, pretty: true))
      Mix.shell().info("#{eval.summary(run)}\n  #{path}\n  #{run["checkout"]}")
    end
  end
end
