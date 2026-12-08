defmodule Workflow.Version do
  @moduledoc """
  The commit this loop's code was built at (`git describe`, e.g.
  `v3.0.76-12-g8eb3189`), kept on every agent run's record and every report: a
  loop takes new code while it runs, so its release alone does not say which
  prompts a step ran with (seen in the auction drill, 2026-12-07). Built again
  whenever the commit has moved.
  """

  @dir __DIR__
  described = fn ->
    case System.cmd("git", ~w(describe --tags --always --dirty), cd: @dir, stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      _no_git -> nil
    end
  end

  @built described.() || to_string(Mix.Project.config()[:version])

  @doc "The commit this code was built at."
  @spec loop() :: String.t()
  def loop, do: @built

  @doc false
  def __mix_recompile__? do
    case System.cmd("git", ~w(describe --tags --always --dirty), cd: @dir, stderr_to_stdout: true) do
      {out, 0} -> String.trim(out) != @built
      _no_git -> false
    end
  end
end
