defmodule Mix.Tasks.Workflow.ManagerEval do
  @moduledoc """
  Plays recorded moments of the project manager again (`Workflow.ManagerEval`)
  and writes what it called and said, one file a run, beside the cases as
  `<cases>.runs/<label>.json`. It calls real models on this machine's `claude`
  login and does nothing else: no tool is run.

      mix workflow.manager_eval path/to/cases.jsonl
      mix workflow.manager_eval path/to/cases.jsonl --label before --limit 10
      mix workflow.manager_eval path/to/cases.jsonl --brief path/to/brief.md --model claude-sonnet-5-5
  """
  @shortdoc "Plays recorded manager turns again and writes what it did"

  use Mix.Task

  @impl true
  def run(args) do
    {opts, [file | _], _} =
      OptionParser.parse(args,
        strict: [
          label: :string,
          limit: :integer,
          brief: :string,
          model: :string,
          at_once: :integer
        ]
      )

    Mix.Task.run("app.config")

    for app <- [:alloy, :alloy_claude_code, :jason],
        do: {:ok, _} = Application.ensure_all_started(app)

    cases =
      file
      |> File.stream!()
      |> Stream.map(&String.trim/1)
      |> Stream.reject(&(&1 == ""))
      |> Enum.map(&Jason.decode!/1)
      |> Enum.take(opts[:limit] || 1_000_000)

    run_opts = [model: opts[:model], brief: opts[:brief] && File.read!(Path.expand(opts[:brief]))]

    runs =
      cases
      |> Task.async_stream(&Workflow.ManagerEval.run(&1, run_opts),
        max_concurrency: opts[:at_once] || 4,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, run} ->
        Mix.shell().info(
          "#{run["id"]}: #{if run["looked"], do: "looked", else: "did not look"}, " <>
            "calls #{inspect(Enum.map(run["calls"], & &1["name"]))}, #{run["ended"]}"
        )

        run
      end)

    label = opts[:label] || DateTime.utc_now() |> DateTime.to_iso8601(:basic)
    out = Path.join(file <> ".runs", label <> ".json")
    File.mkdir_p!(Path.dirname(out))

    File.write!(
      out,
      Jason.encode_to_iodata!(
        %{
          "at" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "brief" => run_opts[:brief] || Workflow.Manager.brief(),
          "model" => opts[:model] || "claude-opus-5-5",
          "runs" => runs
        },
        pretty: true
      )
    )

    ok = Enum.filter(runs, &(&1["ended"] == "ok"))

    Mix.shell().info(
      "looked: #{Enum.count(ok, & &1["looked"])} of #{length(ok)} " <>
        "(#{length(runs) - length(ok)} errored)\n  #{out}"
    )
  end
end
