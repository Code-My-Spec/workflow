defmodule Mix.Tasks.Workflow.Eval.Architect do
  @moduledoc """
  Audits the architect from the transcripts the loop kept
  (`Workflow.Eval.Architect`): every plan and survey work of a project, and
  the build each plan was for. It calls no model and changes nothing.

      mix workflow.eval.architect path/to/the/project's/main/copy
      mix workflow.eval.architect path/to/main/copy --out audit.json

  It prints a line a work and what the audit shows that wants a change, and
  with `--out` writes the whole audit as JSON.
  """
  @shortdoc "Audits the architect's real works from their transcripts"

  use Mix.Task

  @impl true
  def run(args) do
    {opts, [repo | _], _} = OptionParser.parse(args, strict: [out: :string])
    {:ok, _} = Application.ensure_all_started(:jason)

    audit = Workflow.Eval.Architect.audit(Path.expand(repo))
    Mix.shell().info(Workflow.Eval.Architect.summary(audit))

    if out = opts[:out] do
      File.mkdir_p!(Path.dirname(Path.expand(out)))
      File.write!(out, Jason.encode_to_iodata!(audit, pretty: true))
      Mix.shell().info("  #{out}")
    end
  end
end
