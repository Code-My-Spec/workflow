defmodule Workflow.ConfigFile do
  @moduledoc """
  A project's settings, read once as it starts from a JSON file: the service's
  own into the application's settings (`load/0`), each added project's as a
  value (`read/2`, see `Workflow.Projects`).

  The file is `config.json` beside the works directory, where the service keeps
  its other files (`inbox/`, `works/`): by default `~/.workflow/config.json`.
  Its top-level keys are the application settings of the same name, taken as
  they are:

    * `"manager"`: the project manager (see `Workflow.Manager`). Work lands in
      the repository's primary checkout (the first line of `git worktree list`),
      on whatever branch it has, even when its `"repo"` names a linked worktree.
      Its `"hears_every_done"`, when true, has the loop tell it of every work
      that lands; without it the manager is told only of a work that landed with
      gaps its reviewer left, or that landed nothing. Its `"support"`,
      `{"turns": 10}`, is how many turns support takes on one thread before it
      stops and a person is asked (see `Workflow.Support`); it defaults as
      shown, and an old `"minutes"` there is ignored.
    * `"recipients"`: who messages go to and how (see `Workflow.Messages`).
    * `"instructions"`: the path of a text file, the brief given to a chat in the
      answer to MCP `initialize`. Front matter (a block between two `---` lines
      at its start) is dropped. A file that is not there stops the boot. With
      none, a release uses its packaged `instructions.md` (under `RELEASE_ROOT`).
    * `"push"`: `{"remote": ..., "branch": ...}`, where the main copy is pushed
      after a work lands. Each defaults to `"origin"` and `"dev"`. A main copy
      without that remote pushes nothing.
    * `"plugins"`: Claude Code plugin folders in order (see `Workflow.Plugin`),
      each absolute, relative to the repo, or a packaged plugin's name;
    * `"plugin"`: one such folder, as a list of one, absolute
      or read against the manager's `"repo"`. Each agent is given its
      `skills/<role>`. One that names no folder, or a folder with no
      `.claude-plugin/plugin.json`, stops the boot. With none, a release uses
      its packaged `plugin/` (under `RELEASE_ROOT`).
    * `"skills"`, in any agent entry (the manager's `"agent"`, each role under
      its `"agents"`, each recipient): a list of skill folders (see
      `Workflow.Skills`). One without a readable SKILL.md that has a name and a
      description stops the boot, naming it.
    * `"server"`: `{"url": "wss://host/socket/websocket", "project_id": "..."}`
      (and optionally `"state_dir"`): the loop dials out to that server and
      relays its chat to the manager (see `Workflow.Server`). With none, it does not.
    * `"servers"`: a list of more `"server"` objects, each reported to as well
      (every work's report and each push of main), e.g. a local loop on
      `ws://localhost:4000/socket/websocket` that also reports to
      `wss://dev.codemyspec.com/socket/websocket`. `workflow sign-in` signs in
      to each.

  An example:

      {
        "manager": {
          "agent": {"provider": "claude-code"},
          "repo": "/path/to/repo",
          "cap": 3
        },
        "plugin": "plugins/phoenix",
        "recipients": {
          "me": {"kind": "chat"},
          "dev": {"kind": "claude-code", "socket": "/tmp/dev.sock"},
          "other": {"kind": "codex", "thread": "thread-id"}
        }
      }

  With no file the service starts as it would without one. A setting already
  given another way (`-e` code, config) is kept over the file's. A file that is
  not valid JSON stops the boot with a message naming it.
  """

  require Logger

  @keys ["manager", "recipients", "push", "server", "servers"]

  @doc "Where the file is read from."
  @spec path() :: String.t()
  def path, do: Path.join(Path.dirname(Workflow.Run.works_dir()), "config.json")

  @doc "Reads the file into the application's settings: `:ok`, or `{:error, message}`."
  @spec load() :: :ok | {:error, String.t()}
  def load do
    # A setting already given another way is kept over the file's.
    with {:ok, settings} <- read(path(), &(Application.get_env(:workflow, &1) != nil)) do
      for {key, value} <- settings, do: Application.put_env(:workflow, key, value)
      :ok
    end
  end

  @doc """
  The settings `file` gives, by name, each checked: `{:ok, settings}` (none
  with no file), or `{:error, message}`. One that `given?` says is given
  another way is left out.
  """
  @spec read(String.t(), (atom() -> boolean())) :: {:ok, map()} | {:error, String.t()}
  def read(file, given? \\ fn _key -> false end) do
    case read_file(file) do
      {:error, :enoent} ->
        {:ok, %{}}

      {:error, reason} ->
        {:error, "cannot read config file #{file}: #{why(reason)}"}

      {:ok, body} ->
        case Jason.decode(body) do
          {:ok, %{} = settings} ->
            checked(settings, file, given?)

          {:ok, _other} ->
            {:error, "config file #{file} is not a JSON object"}

          {:error, error} ->
            {:error, "config file #{file} is not valid JSON: #{Exception.message(error)}"}
        end
    end
  end

  defp checked(settings, file, given?) do
    # Skills named in an agent entry: relative ones are read against the repo the
    # works are cut from, whose checkouts hold the same folders.
    repo = if is_map(settings["manager"]), do: settings["manager"]["repo"]

    root = if is_binary(repo), do: repo, else: File.cwd!()

    with {:ok, plugin} <- named(plugins(settings, root), file),
         :ok <- named(Workflow.Skills.check_settings(settings, root), file),
         {:ok, brief} <- instructions(settings["instructions"], file, given?.(:instructions)) do
      named =
        for key <- @keys, Map.has_key?(settings, key), do: {String.to_atom(key), settings[key]}

      {:ok,
       for(
         {key, value} <- named ++ [plugin: plugin, instructions: brief],
         value != nil and not given?.(key),
         into: %{},
         do: {key, value}
       )}
    end
  end

  defp named({:error, why}, file), do: {:error, "config file #{file}: #{why}"}
  defp named(ok, _file), do: ok

  # The plugins, kept as absolute folders, in order: `"plugins"`, else the one
  # `"plugin"`; one that is not a plugin stops the boot. With none named, the
  # running release's packaged ones: those its `plugins/default` lists, one name
  # a line, else its one `plugin` folder (an older package), when it has either.
  defp plugins(%{"plugins" => named}, root), do: Workflow.Plugin.check_all(named, root)

  defp plugins(%{"plugin" => named}, root) when named != nil,
    do: Workflow.Plugin.check(named, root)

  defp plugins(_settings, root) do
    default = with "" <> dir <- Workflow.Plugin.packaged_dir(), do: Path.join(dir, "default")

    cond do
      is_binary(default) and File.regular?(default) ->
        default
        |> File.read!()
        |> String.split(~r/\s+/, trim: true)
        |> Workflow.Plugin.check_all(root)

      dir = packaged("plugin") ->
        Workflow.Plugin.check(dir, root)

      true ->
        {:ok, nil}
    end
  end

  # The brief a connecting chat is given: the named file's text, without any front matter.
  # With none named, the running release's packaged instructions.md, when it has one.
  defp instructions(_brief, _file, true), do: {:ok, nil}

  defp instructions(nil, file, false) do
    case packaged("instructions.md") do
      nil -> {:ok, nil}
      brief -> instructions(brief, file, false)
    end
  end

  defp instructions("" <> brief, file, false) do
    case read_file(brief) do
      {:ok, text} ->
        {:ok, strip_front_matter(text)}

      {:error, reason} ->
        {:error, "cannot read instructions file #{brief} named in #{file}: #{why(reason)}"}
    end
  end

  defp instructions(_other, file, false),
    do: {:error, "config file #{file}: \"instructions\" must be the path of a file"}

  @permission "macOS may be holding the read for a permission prompt (a file on a " <>
                "removable or protected volume): allow the loop in System Settings, " <>
                "Privacy & Security, Files and Folders or Full Disk Access"

  @doc """
  Reads a file the loop cannot start without, and never waits on it in silence:
  each `every` ms it is still unread a line says so, and after `tries` of them
  it is given up as `{:error, :etimedout}`. Seen live (issue 59ce03c2): after an
  upgrade macOS held the read of an instructions file on an external drive for
  a permission prompt nobody saw; the service read as started, logged nothing,
  and every project's works on the machine stopped.
  """
  @spec read_file(String.t(), (String.t() -> term()), pos_integer(), pos_integer()) :: term()
  def read_file(path, read \\ &File.read/1, every \\ 10_000, tries \\ 12) do
    task = Task.async(fn -> read.(path) end)
    awaited(task, path, every, tries)
  end

  defp awaited(task, _path, _every, 0) do
    Task.shutdown(task, :brutal_kill)
    {:error, :etimedout}
  end

  defp awaited(task, path, every, tries) do
    case Task.yield(task, every) do
      {:ok, answer} ->
        answer

      nil ->
        Logger.warning("[Workflow.ConfigFile] still waiting to read #{path}: #{@permission}.")
        awaited(task, path, every, tries - 1)
    end
  end

  defp why(:etimedout), do: "it was not read in time. " <> @permission
  defp why(reason), do: to_string(:file.format_error(reason))

  # What `just package` put at the running release's root (`RELEASE_ROOT`), found
  # at each boot, so it follows the installed version across upgrades.
  defp packaged(name) do
    with "" <> root <- System.get_env("RELEASE_ROOT"),
         path = Path.join(root, name),
         true <- File.exists?(path) do
      path
    else
      _none -> nil
    end
  end

  # A skill's front matter: a block between two `---` lines at the very start.
  defp strip_front_matter(text),
    do: String.replace(text, ~r/\A---[ \t]*\r?\n.*?^---[ \t]*(\r?\n|\z)/ms, "", global: false)
end
