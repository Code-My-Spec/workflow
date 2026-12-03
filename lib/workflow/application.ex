defmodule Workflow.Application do
  @moduledoc """
  The loop's processes: what every project shares, once, and each project's
  own under a supervisor of its own (`Workflow.Project`).

      Workflow.Supervisor
      ├── Workflow.Registry             names each project's processes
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
      without_release_erts(System.get_env("PATH", ""), System.get_env("BINDIR"))
    )

    check_path(System.get_env("PATH", ""))

    # Its own settings, from `config.json` beside the works (`Workflow.ConfigFile`).
    # Its workflow files, each naming only steps it has an implementation for
    # (`Workflow.Workflows`).
    with :ok <- Workflow.ConfigFile.load(),
         {:ok, _workflows} <- Workflow.Workflows.load_dir(Workflow.Workflows.dir()),
         {:ok, _plugged} <- Workflow.Workflows.load_dir(Workflow.Workflows.plugin_dir()) do
      Supervisor.start_link(tree(), strategy: :one_for_one, name: Workflow.Supervisor)
    else
      {:error, message} ->
        require Logger
        Logger.error(message)
        {:error, message}
    end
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
  def without_release_erts(path, bindir, os \\ elem(:os.type(), 0))
  def without_release_erts(path, nil, _os), do: path

  def without_release_erts(path, bindir, :win32) do
    # Windows spells one folder many ways: either slash, any case.
    same = fn dir -> dir |> String.replace("/", "\\") |> String.downcase() end
    path |> String.split(";") |> Enum.reject(&(same.(&1) == same.(bindir))) |> Enum.join(";")
  end

  def without_release_erts(path, bindir, _unix),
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

    # Set by cli\service.ps1 on Windows: the loop goes down with the scheduled task.
    staying =
      if System.get_env("WORKFLOW_STOP_WITH_INPUT"), do: [Workflow.StopWithInput], else: []

    [
      {Registry, keys: :unique, name: Workflow.Registry},
      {Workflow.Project, {nil, served != []}}
    ] ++ served ++ staying
  end
end
