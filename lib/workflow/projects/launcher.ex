defmodule Workflow.Projects.Launcher do
  @moduledoc """
  Keeps one loop running for each project (`Workflow.Projects`), as a process
  of its own: the same program, started with the project's folder as its
  `WORKFLOW_HOME`, a free local port and a node name of its own. A project's
  loop that stops is started again at the next look; one whose `config.json`
  is gone is stopped. Every line a loop prints goes to this service's own
  output, after `[<name>]`. The loops stop when the service does.

  Options: `:dir` (where the projects are), `:command` (`{program, args}`, by
  default this release's `start`, or `mix run --no-halt` from source), `:say`
  (given each line) and `:every` (milliseconds between looks; `nil` for none).
  """
  use GenServer
  require Logger

  # Runs the loop, and ends it when this service's end of the pipe closes.
  @wrapper ~S"""
  exec 3<&0
  "$@" &
  pid=$!
  (while read -r _ <&3; do :; done; kill "$pid" 2>/dev/null) &
  watch=$!
  wait "$pid"
  status=$?
  kill "$watch" 2>/dev/null
  exit "$status"
  """

  def start_link(opts \\ []),
    do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @doc "Looks now: starts and stops what has changed. Answers the running projects' names."
  @spec look(GenServer.server()) :: [String.t()]
  def look(launcher), do: GenServer.call(launcher, :look)

  @impl true
  def init(opts) do
    state = %{
      dir: opts[:dir] || Workflow.Projects.dir(),
      command: opts[:command] || command(),
      say: opts[:say] || (&IO.puts/1),
      every: Keyword.get(opts, :every, 5_000),
      running: %{}
    }

    if state.every, do: send(self(), :look)
    {:ok, state}
  end

  @impl true
  def handle_call(:look, _from, state) do
    state = looked(state)
    {:reply, state.running |> Map.values() |> Enum.sort(), state}
  end

  @impl true
  def handle_info(:look, state) do
    Process.send_after(self(), :look, state.every)
    {:noreply, looked(state)}
  end

  def handle_info({port, {:data, {_eol, line}}}, state) do
    with %{^port => name} <- state.running, do: state.say.("[#{name}] #{line}")
    {:noreply, state}
  end

  def handle_info({port, {:exit_status, status}}, state) do
    with %{^port => name} <- state.running,
         do: Logger.warning("[Workflow] the loop for #{name} stopped (status #{status})")

    {:noreply, %{state | running: Map.delete(state.running, port)}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp looked(state) do
    wanted = Map.new(Workflow.Projects.list(state.dir))
    names = MapSet.new(Map.values(state.running))

    kept =
      for {port, name} <- state.running, reduce: %{} do
        kept ->
          if Map.has_key?(wanted, name) do
            Map.put(kept, port, name)
          else
            Logger.info("[Workflow] #{name} is no longer a project: stopping its loop")
            Port.close(port)
            kept
          end
      end

    started =
      for {name, home} <- wanted, name not in names, into: %{} do
        Logger.info("[Workflow] starting the loop for #{name}")
        {start(name, home, state.command), name}
      end

    %{state | running: Map.merge(kept, started)}
  end

  defp start(name, home, {program, args}) do
    set = [
      {"WORKFLOW_HOME", home},
      {"WORKFLOW_PORT", Integer.to_string(free_port())},
      {"WORKFLOW_CHILD", "1"},
      {"RELEASE_NODE", "workflow_" <> String.replace(name, ~r/[^A-Za-z0-9_]/, "_")}
    ]

    # A release works out its own variables again; from source, mix keeps its own.
    unset =
      if System.get_env("RELEASE_ROOT"),
        do:
          for(
            {var, _} <- System.get_env(),
            Workflow.Checkout.release_var?(var),
            do: {var, false}
          ),
        else: []

    env =
      for {var, value} <- unset ++ set,
          do: {String.to_charlist(var), value && String.to_charlist(value)}

    Port.open(
      {:spawn_executable, System.find_executable("sh")},
      [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:line, 8_192},
        {:env, env},
        {:args, ["-c", @wrapper, "workflow", program | args]}
      ]
    )
  end

  defp command do
    case System.get_env("RELEASE_ROOT") do
      "" <> root ->
        {Path.join([root, "bin", System.get_env("RELEASE_PROG", "workflow")]), ["start"]}

      nil ->
        {System.find_executable("mix"), ["run", "--no-halt"]}
    end
  end

  defp free_port do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end
end
