defmodule Mix.Tasks.Workflow.Eval.Baseline do
  @moduledoc """
  Prints a baseline scorecard of every workflow (`Workflow.Eval.Baseline`):
  works by kind and agent runs by step, read from the results and conversation
  files works already left in each repository's git directory. It calls no
  model, changes nothing and asserts nothing.

  With no repository named, it reads every project the loop home configures:
  the manager's repo and each `projects/*/config.json`'s.

      mix workflow.eval.baseline
      mix workflow.eval.baseline path/to/repo other/repo
      mix workflow.eval.baseline --since 2026-12-01 --out baseline.json
  """
  @shortdoc "Prints a scorecard of every workflow from the works on disk"

  use Mix.Task

  alias Workflow.Eval.Baseline

  @impl true
  def run(args) do
    {opts, repos, _} = OptionParser.parse(args, strict: [since: :string, out: :string])

    # Compared as text with each `by.at`, so it must be an ISO date or time.
    with "" <> since <- opts[:since],
         {:error, _} <- Date.from_iso8601(since),
         {:error, _} <- DateTime.from_iso8601(since),
         do: Mix.raise("--since takes an ISO date or UTC time, as 2026-12-01")

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:jason)

    repos = if repos == [], do: Baseline.repos(home()), else: Enum.map(repos, &Path.expand/1)
    result = Baseline.run(repos, since: opts[:since])

    if out = opts[:out], do: File.write!(out, Jason.encode_to_iodata!(result, pretty: true))
    Mix.shell().info(Baseline.print(result))
  end

  # The folder the loop keeps its config in, from the same setting the loop reads.
  defp home, do: Path.dirname(Workflow.Run.works_dir())
end
