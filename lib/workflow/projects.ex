defmodule Workflow.Projects do
  @moduledoc """
  The projects one installed service works on, each a folder
  `projects/<name>/` beside `config.json` (by default `~/.workflow/projects/`)
  holding a `config.json` of its own, its inbox and its works.

  `workflow add` writes one, with the flags `workflow init` takes and
  `--name NAME` (default: the repository folder's name). The running service
  starts on it within a few seconds, in the same program
  (`Workflow.Projects.Watcher`, `Workflow.Project`); no restart, and nothing
  more to install. `workflow projects` lists them.

  A `config.json` in the service's own folder, the one `workflow init` writes,
  is still served as before, beside these.
  """

  @doc "Where the projects' folders are kept."
  @spec dir() :: String.t()
  def dir, do: Path.join(Path.dirname(Workflow.Run.works_dir()), "projects")

  @doc "Each project with a `config.json`, as `{name, its folder}`, by name."
  @spec list(String.t()) :: [{String.t(), String.t()}]
  def list(dir \\ dir()) do
    case File.ls(dir) do
      {:ok, names} ->
        for name <- Enum.sort(names),
            home = Path.join(dir, name),
            File.regular?(Path.join(home, "config.json")),
            do: {name, home}

      {:error, _none} ->
        []
    end
  end

  @doc """
  The project `name` in the folder `home`, its settings read from its
  `config.json` and its plugin's workflow files checked: `{:ok, project}`, or
  `{:error, message}`.
  """
  @spec read(String.t(), String.t()) :: {:ok, Workflow.Project.t()} | {:error, String.t()}
  def read(name, home) do
    with {:ok, settings} <- Workflow.ConfigFile.read(Path.join(home, "config.json")),
         plugged = Workflow.Workflows.plugin_dirs(settings[:plugin]),
         {:ok, _plugged} <- Workflow.Workflows.load_dirs(plugged),
         do: {:ok, Workflow.Project.new(name, home, settings)}
  end

  @doc "Every server the projects' files name, each url once."
  @spec servers(String.t()) :: [map()]
  def servers(dir \\ dir()) do
    servers =
      for {_name, home} <- list(dir),
          {:ok, body} <- [File.read(Path.join(home, "config.json"))],
          {:ok, %{} = settings} <- [Jason.decode(body)],
          %{"url" => "" <> _} = server <- [settings["server"] | List.wrap(settings["servers"])],
          do: server

    Enum.uniq_by(servers, & &1["url"])
  end

  @doc "Runs `workflow add` with `args`, printing the outcome; halts with status 1 on an error."
  @spec main([String.t()]) :: :ok
  def main(args \\ Workflow.Init.release_args()) do
    case add(args, File.cwd!()) do
      {:ok, said} ->
        IO.puts(said)

      {:error, why} ->
        IO.puts(:stderr, "Add failed: #{why}")
        System.halt(1)
    end
  end

  @doc "Prints each project: its name, repository and server project."
  @spec print() :: :ok
  def print do
    case list() do
      [] ->
        IO.puts("No projects in #{dir()}. Add one from its repository: workflow add")

      projects ->
        for {name, home} <- projects do
          settings =
            with {:ok, body} <- File.read(Path.join(home, "config.json")),
                 {:ok, %{} = settings} <- Jason.decode(body),
                 do: settings,
                 else: (_ -> %{})

          repo = get_in(settings, ["manager", "repo"]) || "?"
          project = get_in(settings, ["server", "project_id"]) || "no server"
          IO.puts("#{name}\t#{repo}\t#{project}")
        end

        :ok
    end
  end

  @doc """
  Writes a project's `config.json` from `args` (read against `cwd`): `{:ok,
  what to print}`, or `{:error, why}` with nothing written.
  """
  @spec add([String.t()], String.t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def add(args, cwd, dir \\ dir()) do
    {named, rest} = take_name(args)
    {opts, _, _} = OptionParser.parse(rest, strict: [repo: :string])
    name = named || Path.basename(Path.expand(opts[:repo] || cwd, cwd))

    cond do
      not (name =~ ~r/\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/) ->
        {:error, "--name #{name} must be letters, digits, dots, dashes or underscores"}

      true ->
        with {:ok, said} <- Workflow.Init.run(rest, cwd, Path.join([dir, name, "config.json"])) do
          {:ok,
           said <> "\n\nA running service starts on #{name} by itself, within a few seconds."}
        end
    end
  end

  defp take_name(args, kept \\ [])
  defp take_name(["--name", name | rest], kept), do: {name, Enum.reverse(kept) ++ rest}
  defp take_name(["--name=" <> name | rest], kept), do: {name, Enum.reverse(kept) ++ rest}
  defp take_name([arg | rest], kept), do: take_name(rest, [arg | kept])
  defp take_name([], kept), do: {nil, Enum.reverse(kept)}
end
