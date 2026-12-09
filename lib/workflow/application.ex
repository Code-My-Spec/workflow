defmodule Workflow.Application do
  @moduledoc """
  The loop's processes: what every project shares, once, and each project's
  own under a supervisor of its own (`Workflow.Project`).

      Workflow.Supervisor
      ├── Workflow.Registry             names each project's processes
      ├── Workflow.Turns                the product manager's and architect's turns running
      ├── Workflow.Project              the project at the top (`~/.workflow/config.json`)
      ├── Bandit                        served: the one local port, for every project
      ├── Workflow.Projects.Supervisor  served: a `Workflow.Project` per added project
      └── Workflow.Projects.Watcher     served: starts and stops them as they come and go
  """
  use Application

  @impl true
  def start(_type, _args) do
    # erl puts the release's own erts/bin first on PATH; children must use the project's.
    System.put_env(
      "PATH",
      System.get_env("PATH", "")
      |> without_release_erts(System.get_env("BINDIR"))
      |> with_cargo(System.get_env("CARGO_HOME") || Path.expand("~/.cargo"))
    )

    check_path(System.get_env("PATH", ""))

    # Its own settings, from `config.json` beside the works (`Workflow.ConfigFile`).
    # Its workflow files, each naming only steps it has an implementation for
    # (`Workflow.Workflows`).
    with :ok <- Workflow.ConfigFile.load(),
         {:ok, _workflows} <- Workflow.Workflows.load_dir(Workflow.Workflows.dir()),
         {:ok, _plugged} <- Workflow.Workflows.load_dirs(Workflow.Workflows.plugin_dirs()) do
      Supervisor.start_link(tree(), strategy: :one_for_one, name: Workflow.Supervisor)
    else
      {:error, message} ->
        require Logger
        Logger.error(message)
        {:error, message}
    end
  end

  @doc """
  `path` with `cargo_home`'s `bin` first, when that folder is there and `path`
  lacks it: rustup's tools live there, and a service's PATH has no such entry.
  Seen in the first Dioxus drill (2026-12-08): an agent's shell had no cargo.
  """
  def with_cargo(path, cargo_home) do
    bin = Path.join(cargo_home, "bin")

    if File.dir?(bin) and bin not in String.split(path, ":"),
      do: bin <> ":" <> path,
      else: path
  end

  @needed [
    {"claude", "no agent turn can run"},
    {"git", "no work can be checked out or landed"},
    {"just", "a project's checks and commands can't run"}
  ]

  @doc """
  Logs one line for each of `claude`, `git` and `just` not found on `path`,
  saying how the loop fails without it. Returns `:ok` either way.
  """
  def check_path(path) do
    require Logger

    for {program, without} <- @needed,
        :os.find_executable(String.to_charlist(program), String.to_charlist(path)) == false do
      Logger.warning("[Workflow] `#{program}` is not on PATH: without it, #{without}")
    end

    :ok
  end

  @doc "`path` without the release's own erts `bindir` entry."
  def without_release_erts(path, nil), do: path

  def without_release_erts(path, bindir),
    do: path |> String.split(":") |> Enum.reject(&(&1 == bindir)) |> Enum.join(":")

  @doc "What the application starts, by its settings: served only where a port is configured."
  def tree do
    # Served only where a port is configured: as a dependency it is a library.
    # Only to a Host of 127.0.0.1 or localhost (`Workflow.LocalOnly`). The
    # installed service also works on each project added to it (`Workflow.Projects`).
    served =
      case Application.get_env(:workflow, :port) do
        nil ->
          []

        port ->
          [
            {Bandit, plug: Workflow.LocalOnly, port: port, ip: {127, 0, 0, 1}},
            {DynamicSupervisor, name: Workflow.Projects.Supervisor},
            Workflow.Projects.Watcher
          ]
      end

    [
      {Registry, keys: :unique, name: Workflow.Registry},
      {Registry, keys: :duplicate, name: Workflow.Turns},
      {Workflow.Project, {nil, served != []}}
    ] ++ served
  end
end
