defmodule Workflow.Projects.Watcher do
  @moduledoc """
  Keeps each added project (`Workflow.Projects`) running: its own supervisor
  (`Workflow.Project`), under `Workflow.Projects.Supervisor`. A project is
  started when its `config.json` appears, started again at the next look if it
  went down, and stopped when its `config.json` is gone. One whose
  `config.json` is refused is not started, and says why once for each change
  of the file. No project's going down touches another.

  Options: `:dir` (where the projects are), `:supervisor`, `:served` (whether
  each fills its slots and resumes its works, by default true) and `:every`
  (milliseconds between looks; `nil` for none).
  """
  use GenServer
  require Logger

  def start_link(opts \\ []),
    do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @doc "Looks now: starts and stops what has changed. Answers the running projects' names."
  @spec look(GenServer.server()) :: [String.t()]
  def look(watcher), do: GenServer.call(watcher, :look, :infinity)

  @impl true
  def init(opts) do
    state = %{
      dir: opts[:dir] || Workflow.Projects.dir(),
      supervisor: opts[:supervisor] || Workflow.Projects.Supervisor,
      served: Keyword.get(opts, :served, true),
      every: Keyword.get(opts, :every, 5_000),
      running: %{},
      refused: %{}
    }

    if state.every, do: send(self(), :look)
    {:ok, state}
  end

  @impl true
  def handle_call(:look, _from, state) do
    state = looked(state)
    {:reply, state.running |> Map.keys() |> Enum.sort(), state}
  end

  @impl true
  def handle_info(:look, state) do
    Process.send_after(self(), :look, state.every)
    {:noreply, looked(state)}
  end

  defp looked(state) do
    wanted = Map.new(Workflow.Projects.list(state.dir))

    kept =
      for {name, pid} <- state.running, Process.alive?(pid), reduce: %{} do
        kept ->
          if Map.has_key?(wanted, name) do
            Map.put(kept, name, pid)
          else
            Logger.info("[Workflow] #{name} is no longer a project: stopping it")
            DynamicSupervisor.terminate_child(state.supervisor, pid)
            kept
          end
      end

    Enum.reduce(wanted, %{state | running: kept}, fn {name, home}, state ->
      if Map.has_key?(kept, name), do: state, else: start(state, name, home)
    end)
  end

  defp start(state, name, home) do
    file = Path.join(home, "config.json")
    changed = with {:ok, %{mtime: mtime, size: size}} <- File.stat(file), do: {mtime, size}

    case state.refused[name] != changed && Workflow.Projects.read(name, home) do
      false ->
        state

      {:ok, project} ->
        %{started(state, project) | refused: Map.delete(state.refused, name)}

      {:error, why} ->
        Logger.error("[Workflow] #{name} is not started: #{why}")
        %{state | refused: Map.put(state.refused, name, changed)}
    end
  end

  defp started(state, project) do
    # Down for good after a few crashes in a row: started again here, at the next look.
    spec =
      Supervisor.child_spec({Workflow.Project, {project, state.served}}, restart: :temporary)

    case DynamicSupervisor.start_child(state.supervisor, spec) do
      {:ok, pid} ->
        Logger.info("[Workflow] started on #{project.name}")
        %{state | running: Map.put(state.running, project.name, pid)}

      # Running since before this watcher was started again.
      {:error, {:already_started, pid}} ->
        %{state | running: Map.put(state.running, project.name, pid)}

      # Tried again at the next look.
      {:error, why} ->
        Logger.error("[Workflow] #{project.name} did not start: #{inspect(why)}")
        state
    end
  end
end
