defmodule Mix.Tasks.Workflow.CompactionEval do
  @moduledoc """
  Summarises recorded manager conversations the way a compaction does, once with
  Alloy's own summary instructions and once with the manager's
  (`Workflow.Manager.summary_prompts/0`), and writes both beside the cases as
  `<cases>.runs/<label>.json`. It calls real models on this machine's `claude`
  login and changes nothing.

  A case is one line of JSON: `id`, `conversation` (messages, each `role` and
  `text`), and `needles`: strings a summary must carry word for word. For each
  summary it counts the needles kept, the lines that say where a work stands,
  and the lines that read as a standing rule.

      mix workflow.compaction_eval path/to/compaction.jsonl --label first
  """
  @shortdoc "Compares what two summary formats keep of a recorded conversation"

  use Mix.Task

  alias Alloy.Context.Compactor

  @model "claude-opus-5-5"
  # A line that tells the manager how to behave from now on.
  @rule ~r/\b(always|never|every (reply|message|turn)|from now on|must (always|never|end|begin))\b/i
  # A line that says where a work stands.
  @state ~r/\b(running|queued|in flight|in progress|landed|stopped|waiting on|at (the )?(fix|certify|review|ci|work|copy-setup))\b/i

  @impl true
  def run(args) do
    {opts, [file | _], _} = OptionParser.parse(args, strict: [label: :string, model: :string])
    Mix.Task.run("app.config")

    for app <- [:alloy, :alloy_claude_code, :jason],
        do: {:ok, _} = Application.ensure_all_started(app)

    manager = Workflow.Manager.summary_prompts()

    formats = [
      {"default", Compactor.default_summary_system_prompt(), Compactor.default_summary_prompt()},
      {"manager", manager.system, manager.prompt}
    ]

    cases =
      file
      |> File.stream!()
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.map(&Jason.decode!/1)

    runs =
      for kase <- cases, {name, system, prompt} <- formats do
        {kase, name, system, prompt}
      end
      |> Task.async_stream(
        fn {kase, name, system, prompt} ->
          summarise(kase, name, system, prompt, opts[:model] || @model)
        end,
        max_concurrency: 4,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, run} ->
        Mix.shell().info(
          "#{run["id"]} [#{run["format"]}]: needles #{run["needles_kept"]}/#{run["needles"]}, " <>
            "state lines #{length(run["state_lines"])}, rule lines #{length(run["rule_lines"])}, " <>
            "#{String.length(run["summary"])} characters"
        )

        run
      end)

    out = Path.join(file <> ".runs", (opts[:label] || "run") <> ".json")
    File.mkdir_p!(Path.dirname(out))

    File.write!(
      out,
      Jason.encode_to_iodata!(
        %{"at" => DateTime.utc_now() |> DateTime.to_iso8601(), "runs" => runs},
        pretty: true
      )
    )

    Mix.shell().info("  " <> out)
  end

  defp summarise(kase, name, system, prompt, model) do
    scratch =
      Path.join(System.tmp_dir!(), "compaction-eval-#{System.unique_integer([:positive])}")

    File.mkdir_p!(scratch)

    said =
      Enum.map_join(kase["conversation"], "\n\n", fn message ->
        "[#{message["role"]}]\n#{message["text"]}"
      end)

    result =
      Alloy.run("<conversation>\n#{said}\n</conversation>\n\n#{prompt}",
        provider:
          {AlloyClaudeCode,
           %{model: model, workdir: scratch, env: [{"DISABLE_AUTO_COMPACT", "1"}]}},
        tools: [],
        working_directory: scratch,
        system_prompt: system,
        max_retries: 0,
        max_turns: 1,
        max_tokens: 400_000
      )

    File.rm_rf(scratch)

    summary =
      case result do
        {:ok, ran} -> ran.text || ""
        {:error, ran} -> "ERRORED: #{inspect(ran[:error] || ran, limit: 20)}"
      end

    lines = String.split(summary, "\n")
    needles = kase["needles"] || []

    %{
      "id" => kase["id"],
      "format" => name,
      "summary" => summary,
      "needles" => length(needles),
      "needles_kept" => Enum.count(needles, &String.contains?(summary, &1)),
      "needles_lost" => Enum.reject(needles, &String.contains?(summary, &1)),
      "state_lines" => Enum.filter(lines, &Regex.match?(@state, &1)),
      "rule_lines" => Enum.filter(lines, &Regex.match?(@rule, &1))
    }
  end
end
