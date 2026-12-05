defmodule Workflow.Manager.Guard do
  @moduledoc """
  What the manager's own read, edit, write and shell tools refuse, whatever it
  was told: a deploy or a release, a push, a branch deleted, and any write to
  the main copy. Everything it writes goes into a work's copy and reaches main
  through that work's checks and review, as a coder's does.

  Support's shell (`:read_only`) refuses those and every git change and file
  write anywhere: it only reads.

  It matches the command's text, so it stops the plain ways, not every way: the
  brief says the rest.
  """

  # Ships something, or starts the workflow that does.
  @ships ~r/\b(kamal|fly|flyctl)\s+(deploy|rollback|redeploy|app\s+boot|setup)\b|\bgh\s+(release|workflow\s+run)\b|\bmix\s+(hex\.publish|release)\b|\bgit\s+(-C\s+\S+\s+)?tag\b|\bbrew\s+services\b|prod_release|\bdeploy\w*\.sh\b/

  @push ~r/\bgit\s+(-C\s+\S+\s+)?push\b/
  @branch_gone ~r/\bgit\s+(-C\s+\S+\s+)?branch\s+(-\w*[dD]\w*|--delete)\b|\bgit\s+(-C\s+\S+\s+)?worktree\s+remove\b/
  # Changes a checkout's branch or tree through git.
  @git_writes ~r/\bgit\s+(-C\s+\S+\s+)?(commit|merge|rebase|reset|cherry-pick|revert|am|apply|pull|checkout|switch|restore|stash|add|rm|mv|clean)\b/

  # A command whose job is writing files.
  @file_writes ~r/\b(rm|rmdir|mv|cp|tee|touch|mkdir|chmod|ln|truncate|dd)\s|\bsed\s+(-\w*i|--in-place)/

  # What a redirection may send output to and still write no file.
  @no_file ~r/\d*>>?\s*\/dev\/null|&>\s*\/dev\/null|\d*>&\d/

  @doc """
  Why a shell command is refused, run in the main copy (`:main`), a work's
  (`:copy`), or by one who only reads (`:read_only`); nil when it may run.
  """
  @spec bash(String.t(), :main | :copy | :read_only) :: String.t() | nil
  def bash(command, place) do
    cond do
      place == :read_only and writes?(command) ->
        "Refused: you only read. No git changes, file writes, redirections into files, " <>
          "deploys or pushes. Nothing was run."

      Regex.match?(@ships, command) ->
        "Refused: deploying and releasing are never yours. Nothing was run. If the owner needs " <>
          "one, tell them so in plain words."

      Regex.match?(@push, command) ->
        "Refused: you never push. A work's own promote step pushes what its review passed. " <>
          "Nothing was run."

      Regex.match?(@branch_gone, command) ->
        "Refused: you never delete a branch or a work's copy. `stop` takes a work away, when " <>
          "the owner says to. Nothing was run."

      place == :main and Regex.match?(@git_writes, command) ->
        "Refused: this would change the main copy, which only a work's promote step writes. " <>
          "Nothing was run. Run it in a work's copy (give `work`), or start a task for it."

      true ->
        nil
    end
  end

  defp writes?(command) do
    Enum.any?(
      [@ships, @push, @branch_gone, @git_writes, @file_writes],
      &Regex.match?(&1, command)
    ) or
      Regex.match?(~r/(?<![-=])>/, String.replace(command, @no_file, ""))
  end

  @doc "Why writing `path` is refused: it is in the main copy `main`; nil when it may be written."
  @spec write(String.t(), String.t() | nil) :: String.t() | nil
  def write(_path, nil), do: nil

  def write(path, main) do
    if path == main or String.starts_with?(path, main <> "/"),
      do:
        "Refused: #{path} is in the main copy, which only a work's promote step writes. " <>
          "Nothing was written. Write it in a work's copy (give `work`): pause a work first, " <>
          "or start a task of your own with start_task."
  end
end
