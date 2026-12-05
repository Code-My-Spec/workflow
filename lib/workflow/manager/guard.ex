defmodule Workflow.Manager.Guard do
  @moduledoc """
  What the manager's own read, edit, write and shell tools refuse, whatever it
  was told: a deploy or a release, a push, a branch deleted, and any write to
  the main copy. Everything it writes goes into a work's copy and reaches main
  through that work's checks and review, as a coder's does.

  It matches the command's text, so it stops the plain ways, not every way: the
  brief says the rest.
  """

  # Ships something, or starts the workflow that does.
  @ships ~r/\b(kamal|fly|flyctl)\s+(deploy|rollback|redeploy|app\s+boot|setup)\b|\bgh\s+(release|workflow\s+run)\b|\bmix\s+(hex\.publish|release)\b|\bgit\s+(-C\s+\S+\s+)?tag\b|\bbrew\s+services\b|prod_release|\bdeploy\w*\.sh\b/

  @push ~r/\bgit\s+(-C\s+\S+\s+)?push\b/
  @branch_gone ~r/\bgit\s+(-C\s+\S+\s+)?branch\s+(-\w*[dD]\w*|--delete)\b|\bgit\s+(-C\s+\S+\s+)?worktree\s+remove\b/
  # Changes a checkout's branch or tree through git.
  @git_writes ~r/\bgit\s+(-C\s+\S+\s+)?(commit|merge|rebase|reset|cherry-pick|revert|am|apply|pull|checkout|switch|restore|stash|add|rm|mv|clean)\b/

  @doc "Why a shell command is refused, run in the main copy (`:main`) or a work's (`:copy`); nil when it may run."
  @spec bash(String.t(), :main | :copy) :: String.t() | nil
  def bash(command, place) do
    cond do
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
