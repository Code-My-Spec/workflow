defmodule Workflow.ProjectTest do
  # Each test's projects are named for it alone, under a supervisor of its own.
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn

  alias Workflow.Project
  alias Workflow.Projects.Watcher

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    projects = Path.join(dir, "projects")
    unique = System.unique_integer([:positive])
    one = "one-#{unique}"
    two = "two-#{unique}"

    # One has a manager, whose works are cut from a repo of its own; the other has none.
    config(projects, one, %{"manager" => %{"repo" => Path.join(dir, "shop")}})
    config(projects, two, %{})

    supervisor = start_supervised!({DynamicSupervisor, []})

    watcher =
      start_supervised!(
        {Watcher, dir: projects, supervisor: supervisor, served: false, every: nil}
      )

    %{projects: projects, one: one, two: two, watcher: watcher}
  end

  defp config(projects, name, settings) do
    home = Path.join(projects, name)
    File.mkdir_p!(home)
    File.write!(Path.join(home, "config.json"), Jason.encode!(settings))
  end

  # What `fun` answers, run by a process working for the project `name`.
  defp within(name, fun) do
    Task.async(fn ->
      Project.enter(Project.find(name))
      fun.()
    end)
    |> Task.await()
  end

  defp request(path, body) do
    Task.async(fn ->
      conn(:post, path, Jason.encode!(body))
      |> put_req_header("content-type", "application/json")
      |> Map.put(:host, "localhost")
      |> Workflow.LocalOnly.call(Workflow.LocalOnly.init([]))
    end)
    |> Task.await()
  end

  defp running(name),
    do: GenServer.whereis({:via, Registry, {Workflow.Registry, {name, Project}}})

  test "two projects run side by side, each with its own settings and its own processes",
       %{tmp_dir: dir, projects: projects, one: one, two: two, watcher: watcher} do
    assert Watcher.look(watcher) == [one, two]

    assert within(one, &Workflow.Manager.configured/0) == %{"repo" => Path.join(dir, "shop")}
    assert within(two, &Workflow.Manager.configured/0) == nil
    assert within(one, &Workflow.Run.works_dir/0) == Path.join([projects, one, "works"])
    assert within(two, &Workflow.Run.works_dir/0) == Path.join([projects, two, "works"])

    # What one's agents have said is not the other's.
    agents = fn name ->
      within(name, fn -> GenServer.whereis(Project.via(Workflow.Agents)) end)
    end

    assert is_pid(agents.(one)) and is_pid(agents.(two))
    assert agents.(one) != agents.(two)
    assert agents.(one) != Process.whereis(Workflow.Agents)

    within(one, fn -> Agent.update(Project.via(Workflow.Agents), &Map.put(&1, :said, "one's")) end)

    assert within(one, fn -> Agent.get(Project.via(Workflow.Agents), & &1) end) == %{
             said: "one's"
           }

    assert within(two, fn -> Agent.get(Project.via(Workflow.Agents), & &1) end) == %{}

    # A task started for a project works for it, as does a task that one starts.
    test = self()

    within(one, fn ->
      require Project

      Project.task(fn ->
        send(test, {:task, Project.get(:works_dir)})
        Task.async(fn -> send(test, {:inner, Project.get(:works_dir)}) end) |> Task.await()
      end)
    end)

    works = Path.join([projects, one, "works"])
    assert_receive {:task, ^works}
    assert_receive {:inner, ^works}
  end

  test "the one port serves each project under /p/<name>, and the one at the top elsewhere",
       %{one: one, two: two, watcher: watcher} do
    Watcher.look(watcher)

    # One has a manager to say something to; two has none.
    assert %{status: 422} = request("/p/#{one}/manager", %{})
    assert %{status: 404, resp_body: body} = request("/p/#{two}/manager", %{})
    assert body =~ "no manager is configured"
    assert %{status: 404, resp_body: body} = request("/p/nobody/manager", %{})
    assert body =~ "no project nobody is running"
  end

  test "a project whose config.json is gone is stopped, and the other runs on",
       %{projects: projects, one: one, two: two, watcher: watcher} do
    assert Watcher.look(watcher) == [one, two]
    stopped = Process.monitor(running(one))
    kept = running(two)

    File.rm!(Path.join([projects, one, "config.json"]))
    assert Watcher.look(watcher) == [two]
    assert_receive {:DOWN, ^stopped, :process, _pid, _why}
    assert Project.find(one) == nil
    assert running(two) == kept
    assert within(two, fn -> Agent.get(Project.via(Workflow.Agents), & &1) end) == %{}

    # Added again, it is started again; nothing running starts twice.
    config(projects, one, %{})
    assert Watcher.look(watcher) == [one, two]
    assert running(two) == kept
  end

  test "a project that goes down leaves the other running, and is started again at the next look",
       %{one: one, two: two, watcher: watcher} do
    assert Watcher.look(watcher) == [one, two]
    crashed = running(one)
    kept = running(two)
    within(two, fn -> Agent.update(Project.via(Workflow.Agents), &Map.put(&1, :said, "kept")) end)

    downs =
      for {_id, pid, _type, _modules} <- Supervisor.which_children(crashed), is_pid(pid) do
        Process.monitor(pid)
      end ++ [Process.monitor(crashed)]

    Process.exit(crashed, :kill)
    for down <- downs, do: assert_receive({:DOWN, ^down, :process, _pid, _why})

    assert running(two) == kept
    assert within(two, fn -> Agent.get(Project.via(Workflow.Agents), & &1) end) == %{said: "kept"}

    assert Watcher.look(watcher) == [one, two]
    assert is_pid(running(one)) and running(one) != crashed
    assert running(two) == kept
  end

  test "a project whose config.json is refused is not started, and the others are",
       %{projects: projects, one: one, two: two, watcher: watcher} do
    bad = "bad-#{System.unique_integer([:positive])}"
    File.mkdir_p!(Path.join(projects, bad))
    File.write!(Path.join([projects, bad, "config.json"]), "{not json")

    assert Watcher.look(watcher) == [one, two]
    assert Watcher.look(watcher) == [one, two]

    config(projects, bad, %{})
    assert Watcher.look(watcher) == Enum.sort([bad, one, two])
  end
end

defmodule Workflow.ProjectManagersTest do
  # Not async: the manager's run is app-wide.
  use ExUnit.Case

  alias Workflow.Project
  alias Workflow.Projects.Watcher

  @moduletag :tmp_dir

  test "each project's manager takes its own messages, one's turn not waiting on the other's",
       %{tmp_dir: dir} do
    projects = Path.join(dir, "projects")
    unique = System.unique_integer([:positive])
    names = ["one-#{unique}", "two-#{unique}"]

    for name <- names do
      repo = Path.join(dir, name)
      File.mkdir_p!(Path.join(projects, name))
      File.mkdir_p!(repo)

      File.write!(
        Path.join([projects, name, "config.json"]),
        Jason.encode!(%{
          "manager" => %{"agent" => %{"provider" => "claude-code"}, "repo" => repo}
        })
      )
    end

    supervisor = start_supervised!({DynamicSupervisor, []})

    watcher =
      start_supervised!(
        {Watcher, dir: projects, supervisor: supervisor, served: false, every: nil}
      )

    assert Watcher.look(watcher) == names
    [one, two] = names
    test = self()

    Application.put_env(:workflow, :manager_run, fn text, opts ->
      send(test, {:turn, self(), Project.current().name, Workflow.Manager.configured()["repo"]})
      if text == "wait", do: receive(do: (:go -> :ok))

      {:ok,
       %{
         text: "#{Project.current().name} answered",
         messages: opts[:messages] ++ [Alloy.Message.user(text), Alloy.Message.assistant("a")],
         metadata: %{}
       }}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :manager_run) end)

    tell = fn name, text ->
      Task.async(fn ->
        Project.enter(Project.find(name))
        Workflow.Manager.tell(text)
      end)
    end

    # One's manager is at work on a message, and stays at it.
    waiting = tell.(one, "wait")
    repo = Path.join(dir, one)
    assert_receive {:turn, turn, ^one, ^repo}, 5_000

    # Two's answers meanwhile, from its own settings.
    assert Task.await(tell.(two, "hello")) == "#{two} answered"
    repo = Path.join(dir, two)
    assert_received {:turn, _turn, ^two, ^repo}

    send(turn, :go)
    assert Task.await(waiting) == "#{one} answered"

    # Each kept its conversation in its own folder.
    for name <- names, do: assert(File.exists?(Path.join([projects, name, "manager.bin"])))
  end
end
