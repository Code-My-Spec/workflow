defmodule Workflow.Plugin do
  @moduledoc """
  The plugins the loop runs with: Claude Code plugin folders, in order, named by
  `"plugins"` (or one, by `"plugin"`) in the config file, or told by the server
  for the project (`tell/1`), which wins. Each has `.claude-plugin/plugin.json`
  at its root and `skills/<role>/SKILL.md` under it; each agent the loop runs is
  given its role's folder from every plugin that has one. A `.mcp.json` at a
  plugin's root gives each Claude Code agent its MCP servers. A plain file
  `guards` at its root lists the paths a reviewer is shown changes to (see
  `Workflow.StaticReview`), and a plain file `tests` the folders the project's
  tests are in (`tests/0`). Where two plugins name the same workflow or MCP
  server, the later one wins.

  All the loop knows of a language is in the plugins.
  """

  @doc "The plugin folders in use, absolute, in order; none with no plugin."
  @spec dirs() :: [String.t()]
  def dirs do
    project = Workflow.Project.current()

    case :persistent_term.get({__MODULE__, project && project.name}, nil) do
      nil -> List.wrap(Workflow.Project.get(:plugin))
      told -> told
    end
  end

  @doc """
  Takes the plugins the server names for the calling process's project, each a
  plugin's name, in place of the config file's list: a config file's plugin of
  that name (so a project can run a plugin from its own checkout), else the
  packaged one (`packaged/1`): `:ok`,
  or `{:error, why}` naming the first that is not packaged here, with nothing
  changed. An empty list or nil goes back to the config file's.
  """
  @spec tell([String.t()] | nil) :: :ok | {:error, String.t()}
  def tell(names) do
    project = Workflow.Project.current()
    key = {__MODULE__, project && project.name}

    case names do
      [_ | _] ->
        own = List.wrap(Workflow.Project.get(:plugin))

        find = fn name ->
          is_binary(name) && (Enum.find(own, &(name(&1) == name)) || packaged(name))
        end

        case Enum.find(names, &(!find.(&1))) do
          nil -> :persistent_term.put(key, Enum.map(names, find))
          missing -> {:error, "the plugin #{inspect(missing)} is not packaged with this loop"}
        end

      _none ->
        :persistent_term.erase(key)
        :ok
    end
  end

  @doc """
  The folder of the packaged plugin named `name`: `plugins/<name>` at the
  running release's root (`RELEASE_ROOT`) or under `:plugins_dir`; nil with none.
  """
  @spec packaged(String.t()) :: String.t() | nil
  def packaged(name) do
    with "" <> root <- packaged_dir(),
         true <- name =~ ~r/\A[A-Za-z0-9_-]+\z/,
         dir = Path.join(root, name),
         true <- File.regular?(manifest(dir)) do
      dir
    else
      _none -> nil
    end
  end

  @doc "Where packaged plugins are: `:plugins_dir`, else `plugins` at the release's root; nil with neither."
  @spec packaged_dir() :: String.t() | nil
  def packaged_dir do
    case Application.get_env(:workflow, :plugins_dir) do
      nil ->
        with "" <> root <- System.get_env("RELEASE_ROOT"),
             dir = Path.join(root, "plugins"),
             true <- File.dir?(dir),
             do: dir,
             else: (_none -> nil)

      dir ->
        dir
    end
  end

  @doc """
  What every recipe and every agent's shell the loop starts is given of the
  plugins: CODEMYSPEC_PLUGINS as every folder, absolute, joined by `:`;
  CODEMYSPEC_PLUGIN_<NAME> as each one's folder, by the name in its
  plugin.json (its folder's name without one), upper case with `_` for any
  other character; and CODEMYSPEC_PLUGIN as the first. Nothing with no plugin.
  """
  @spec env() :: [{String.t(), String.t()}]
  def env do
    case Enum.map(dirs(), &Path.expand/1) do
      [] ->
        []

      [first | _] = dirs ->
        [{"CODEMYSPEC_PLUGIN", first}, {"CODEMYSPEC_PLUGINS", Enum.join(dirs, ":")}] ++
          for(dir <- dirs, do: {"CODEMYSPEC_PLUGIN_" <> variable(name(dir)), dir})
    end
  end

  @doc """
  The plugins' checks for a work of `kind`: each plugin's file `checks/<kind>`,
  in order. The loop runs them after the project's own certify passes
  (`Workflow.Checkout.checks/5`), so a plugin can hold a kind of work to a rule
  of its stack that no project recipe knows.
  """
  @spec checks(String.t() | nil) :: [String.t()]
  def checks("" <> kind) do
    if kind =~ ~r/\A[a-z0-9-]+\z/,
      do:
        for(dir <- dirs(), path = Path.join([dir, "checks", kind]), File.regular?(path), do: path),
      else: []
  end

  def checks(_none), do: []

  @doc "A plugin folder's name: the `name` in its plugin.json, else its folder's name."
  @spec name(String.t()) :: String.t()
  def name(dir) do
    with {:ok, body} <- File.read(manifest(dir)),
         {:ok, %{"name" => "" <> name}} when name != "" <- Jason.decode(body) do
      name
    else
      _none -> Path.basename(dir)
    end
  end

  defp variable(name), do: name |> String.upcase() |> String.replace(~r/[^A-Z0-9]/, "_")

  @doc """
  The plugins named by `named`, one path or a list of them, each as `check/2`
  reads one: `{:ok, absolute folders}`, or the first one's `{:error, why}`.
  A name that is no folder against `repo` is a packaged plugin's (`packaged/1`).
  """
  @spec check_all(term(), String.t()) :: {:ok, [String.t()]} | {:error, String.t()}
  def check_all(named, repo) when is_list(named) do
    Enum.reduce_while(named, {:ok, []}, fn one, {:ok, dirs} ->
      case check(by_name(one, repo), repo) do
        {:ok, dir} -> {:cont, {:ok, dirs ++ [dir]}}
        error -> {:halt, error}
      end
    end)
  end

  def check_all(other, _repo),
    do: {:error, "plugins must be a list of folders, not #{inspect(other)}"}

  defp by_name("" <> one, repo) do
    if File.dir?(Path.expand(one, repo)), do: one, else: packaged(one) || one
  end

  defp by_name(other, _repo), do: other

  @doc """
  The plugin named by `path`, read against `repo` when relative: `{:ok,
  absolute folder}`, or `{:error, why}` when it names no folder or one with no
  `.claude-plugin/plugin.json`.
  """
  @spec check(term(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def check("" <> path, repo) do
    dir = Path.expand(path, repo)

    cond do
      not File.dir?(dir) ->
        {:error, "plugin #{path} names no folder"}

      not File.regular?(manifest(dir)) ->
        {:error, "plugin #{path} has no .claude-plugin/plugin.json"}

      true ->
        {:ok, dir}
    end
  end

  def check(other, _repo),
    do: {:error, "plugin must be the path of a folder, not #{inspect(other)}"}

  defp manifest(dir), do: Path.join([dir, ".claude-plugin", "plugin.json"])

  @doc "The skill folders the plugins give `role`: each one's `skills/<role>`, when it has one."
  @spec skills(atom() | String.t()) :: [String.t()]
  def skills(role) do
    for dir <- dirs(),
        folder = Path.join([dir, "skills", to_string(role)]),
        File.dir?(folder),
        do: folder
  end

  @doc "Each plugin with a `.mcp.json` (the MCP servers each Claude Code agent is given), as `{its file, its folder}`."
  @spec mcp() :: [{String.t(), String.t()}]
  def mcp do
    for dir <- dirs(), path = Path.join(dir, ".mcp.json"), File.regular?(path), do: {path, dir}
  end

  @doc """
  The guards in the plugins' `guards` files, one per line (blank lines and `#`
  lines skipped): `{paths, suffixes}`, a line starting with `*` being a suffix.
  None with no file.
  """
  @spec guards() :: {[String.t()], [String.t()]}
  def guards do
    {suffixes, paths} = "guards" |> lines() |> Enum.split_with(&String.starts_with?(&1, "*"))
    {paths, Enum.map(suffixes, &String.trim_leading(&1, "*"))}
  end

  @doc """
  The folders a project's tests are in, read against the work's project: every
  line of the plugins' `tests` files (blank lines and `#` lines skipped), each
  once. `test` where no plugin has such a file.
  """
  @spec tests() :: [String.t()]
  def tests do
    case lines("tests") do
      [] -> ["test"]
      folders -> folders
    end
  end

  defp lines(file) do
    for(
      dir <- dirs(),
      {:ok, text} <- [File.read(Path.join(dir, file))],
      line <- String.split(text, ~r/\r?\n/),
      line = String.trim(line),
      line != "" and not String.starts_with?(line, "#"),
      do: line
    )
    |> Enum.uniq()
  end
end
