defmodule Workflow.Project do
  @moduledoc """
  One project the loop works on: its settings, as a value, and the supervisor
  of its own processes.

  The settings are a project's `config.json` as read (`Workflow.ConfigFile`),
  with its folder and its works directory. A process working for a project
  holds them (`enter/1`); every process the loop starts for that work is given
  them (`task/1`, `bound/1`), and a task that was not finds them in the process
  that started it. `get/2` reads one setting of the project the calling
  process works for.

  A process that works for no project reads the application's own settings:
  the ones `~/.workflow/config.json` gave at boot (`Workflow.ConfigFile.load/0`),
  `-e` code, or the application depending on this one. That is the project at
  the top, started here as any other is, with `nil` for its settings, and its
  processes named by their modules alone.

  As a supervisor it holds a project's own processes: what its agents have
  said (`Workflow.Agents`), its manager's one message at a time
  (`Workflow.Manager`), the tasks its works run in, its lines to the server
  (`Workflow.Server`) and, served, its queue's tick and the resuming of the
  works it had in flight. Each is named in `Workflow.Registry` by the
  project's name (`via/1`). Stopped, its works' agents are ended; the works
  stay in flight in its works directory, and carry on when it starts again.
  """
  use Supervisor
  require Logger

  @settings [:manager, :recipients, :push, :server, :servers, :plugin, :instructions]
  defstruct [:name, :home, :works_dir | @settings]

  @type t :: %__MODULE__{name: String.t(), home: String.t(), works_dir: String.t()}

  @doc "The project named `name` in the folder `home`, with the `settings` its config file gave."
  @spec new(String.t(), String.t(), map()) :: t()
  def new(name, home, settings) do
    struct!(
      __MODULE__,
      settings
      |> Map.take(@settings)
      |> Map.merge(%{name: name, home: home, works_dir: Path.join(home, "works")})
    )
  end

  @doc "Makes the calling process work for `project` (nil: the one at the top)."
  @spec enter(t() | nil) :: :ok
  def enter(nil), do: :ok

  def enter(%__MODULE__{name: name} = project) do
    Process.put(__MODULE__, project)
    Logger.metadata(project: name)
    :ok
  end

  @doc "Makes the calling process work for no project but the one at the top."
  @spec leave() :: :ok
  def leave do
    Process.delete(__MODULE__)
    Logger.metadata(project: nil)
    :ok
  end

  @doc """
  The project the calling process works for, or nil for the one at the top. A
  task that was never given one works for the project of the process that
  started it.
  """
  @spec current() :: t() | nil
  def current do
    case Process.get(__MODULE__) do
      nil ->
        with %__MODULE__{} = project <- Enum.find_value(Process.get(:"$callers", []), &held/1) do
          enter(project)
          project
        end

      project ->
        project
    end
  end

  defp held(pid) when is_pid(pid) do
    with {:dictionary, dictionary} <- Process.info(pid, :dictionary),
         {__MODULE__, project} <- List.keyfind(dictionary, __MODULE__, 0),
         do: project,
         else: (_none -> nil)
  end

  defp held(_named), do: nil

  @doc "One setting of the calling process's project: `:works_dir` or a `config.json` key."
  @spec get(atom(), term()) :: term()
  def get(key, default \\ nil) do
    case current() do
      nil -> Application.get_env(:workflow, key, default)
      project -> Map.get(project, key) || default
    end
  end

  @doc "The name `module`'s process has in the calling process's project."
  @spec via(module()) :: GenServer.name()
  def via(module), do: via(current(), module)

  @spec via(t() | nil, module()) :: GenServer.name()
  def via(nil, module), do: module

  def via(%__MODULE__{name: name}, module),
    do: {:via, Registry, {Workflow.Registry, {name, module}}}

  @doc "The running project named `name`, or nil."
  @spec find(String.t()) :: t() | nil
  def find(name) do
    case Registry.lookup(Workflow.Registry, {name, __MODULE__}) do
      [{_pid, project}] -> project
      [] -> nil
    end
  end

  @doc """
  `fun`, a function of no arguments written at the call, to be run by another
  process for the calling process's project.
  """
  defmacro bound(fun) do
    quote do
      project = Workflow.Project.current()
      fun = unquote(fun)

      fn ->
        Workflow.Project.enter(project)
        fun.()
      end
    end
  end

  @doc """
  Runs `fun`, a function of no arguments written at the call, in the
  background for the calling process's project: one of the project's own
  tasks, which end when the project is stopped.
  """
  defmacro task(fun) do
    quote do
      Workflow.Project.start_task(Workflow.Project.bound(unquote(fun)))
    end
  end

  @doc false
  def start_task(fun) do
    case GenServer.whereis(via(Task.Supervisor)) do
      nil -> Task.start(fun)
      tasks -> Task.Supervisor.start_child(tasks, fun)
    end
  end

  @doc "Starts `project`'s processes. `served`: it also fills its slots and resumes its works."
  def start_link({project, served}) do
    name =
      case project do
        nil ->
          __MODULE__

        %__MODULE__{name: name} ->
          {:via, Registry, {Workflow.Registry, {name, __MODULE__}, project}}
      end

    Supervisor.start_link(__MODULE__, {project, served}, name: name)
  end

  def child_spec({project, _served} = arg) do
    %{
      id: {__MODULE__, project && project.name},
      start: {__MODULE__, :start_link, [arg]},
      type: :supervisor
    }
  end

  @impl true
  def init({project, served}) do
    enter(project)

    holding = fn state ->
      fn ->
        enter(project)
        state
      end
    end

    # First, so it is stopped last: the project's tasks are gone by then. The
    # one at the top stops only with the whole program, and its turns with it.
    ending = if project, do: [{Workflow.Project.Ending, project}], else: []

    remembered = %{
      id: Workflow.Agents,
      start: {Agent, :start_link, [holding.(%{}), [name: via(project, Workflow.Agents)]]}
    }

    # Its messages are run in this process, one at a time (`Workflow.Manager.tell/1`).
    manager = %{
      id: Workflow.Manager,
      start: {Agent, :start_link, [holding.(nil), [name: via(project, Workflow.Manager)]]}
    }

    tasks = {Task.Supervisor, name: via(project, Task.Supervisor)}

    # Dials out to the server, where the settings name one (`Workflow.Server`).
    # Each `"servers"` entry gets a line of its own beside it.
    dialed =
      for {%{"url" => "" <> _, "project_id" => "" <> _} = server, module} <-
            [{get(:server), Workflow.Server}] ++
              Enum.with_index(get(:servers) || [], &{&1, Workflow.Server.name(&2 + 1)}) do
        Supervisor.child_spec({Workflow.Server, {server, via(project, module), project}},
          id: module
        )
      end

    # Served, it looks now and then for a free slot, which another project
    # may have freed, for its queue (`Workflow.Run.next_in_slot/0`). Works a
    # service that went down left in flight carry on.
    running =
      if served do
        [
          %{id: :queue_tick, start: {Task, :start_link, [bound(&tick/0)]}},
          %{
            id: :resume,
            start: {Task, :start_link, [bound(&Workflow.Run.resume/0)]},
            restart: :temporary
          }
        ]
      else
        []
      end

    Supervisor.init(ending ++ [remembered, manager, tasks] ++ dialed ++ running,
      strategy: :one_for_one
    )
  end

  defp tick do
    Process.sleep(5_000)

    try do
      Workflow.Run.next_in_slot()
    catch
      kind, why ->
        Logger.warning("[Workflow] no slot filled: #{Exception.format_banner(kind, why)}")
    end

    tick()
  end
end

defmodule Workflow.Project.Ending do
  @moduledoc false
  # A project's turns run outside its tasks, watched by them (`Workflow.Run`):
  # as the project stops, each is ended, its work left in flight.
  use GenServer

  def start_link(project), do: GenServer.start_link(__MODULE__, project)

  @impl true
  def init(project) do
    Process.flag(:trap_exit, true)
    Workflow.Project.enter(project)
    {:ok, project}
  end

  @impl true
  def terminate(_reason, _project), do: Workflow.Run.end_all_turns()
end
