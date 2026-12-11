defmodule Workflow.Checkout do
  @moduledoc """
  Everything the loop reads from, or does to, a checkout: its snapshot from git,
  its checks, and the merge that promotes it. The main copy is the first
  worktree git lists (the repository's primary checkout, even when the repo a
  work names is a linked worktree of it), and its branch is whatever it has
  checked out: work lands there. A work
  that names only a repository gets a worktree checkout cut beside it, taken
  away and its branch deleted once the work is done.

  What was found at each tree is kept in the repository's own git directory
  (`workflow/<id>.json`), so the loop needs no store.
  """

  require Logger
  require Workflow.Project

  @doc """
  Makes a worktree checkout for `id` beside `repo`, on a branch named for its
  `kind`, reusing one already there. The first time, before the work ever starts,
  the project's own `just copy-setup` makes it runnable in `project`: what a copy
  needs is the project's business, not the loop's. Cut at the commit `at`, where
  given, else at `repo`'s HEAD. Answers its root, or `{:error, reason}` with the
  recipe's output where copy-setup is missing or fails; that copy is taken away
  again, so a later hand-in sets one up afresh rather than reuse a half-made one.

  One reused, not cut at `at`, merges the main copy's branch first; where that
  merge fails it is aborted, and `{:conflict, reason}` names the conflicting files:
  the copy is still there, for the work's own agent to merge in.
  """
  @spec own(String.t(), String.t(), String.t(), String.t() | nil, String.t() | nil) ::
          String.t() | {:error, String.t()} | {:conflict, String.t()}
  def own(repo, kind, id, project, at \\ nil) do
    root = root(repo, id)

    cond do
      not File.dir?(root) or copying?(repo, id) -> cut(repo, kind, id, project, at)
      at -> root
      true -> take_main(repo, root, project)
    end
  end

  @doc """
  Whether the copy for `id` beside `repo` was begun and its copy-setup has not
  yet passed: a half-made copy, cut short (seen live: by a restart), never
  reused as finished.
  """
  @spec copying?(String.t(), String.t()) :: boolean()
  def copying?(repo, id), do: File.exists?(copying(repo, id))

  # Marked before the copy is begun, cleared once copy-setup passes.
  defp copying(repo, id), do: Path.rootname(path(repo, id)) <> ".copying"

  # What a copy cut short left, its worktree and its branch, taken away so it is
  # made afresh.
  defp unmake(repo, root, branch) do
    git(repo, ["worktree", "remove", "--force", root])
    File.rm_rf(root)
    git(repo, ["worktree", "prune"])
    git(repo, ["branch", "-D", branch])
  end

  # Seen live: a story handed in again by id resumed a kept branch that had never
  # merged main, ran the old justfile's `run` recipe, and stopped the same way thrice.
  # Seen live: main brought a dependency bump, and every check after the merge
  # failed on stale deps. A merge that moved the copy runs its copy-setup again.
  defp merge_main(root, main, project) do
    with {:ok, out} = merged <- git(root, ["merge", "--no-edit", main]) do
      unless out =~ "Already up to date", do: copy_setup(Path.join(root, project || "."))
      merged
    end
  end

  defp take_main(repo, root, project) do
    with %{branch: main} <- landing(repo),
         {:error, why} <- merge_main(root, main, project) do
      {_listed, files} = git(root, ~w(diff --name-only --diff-filter=U))
      git(root, ~w(merge --abort))

      named =
        if files == "",
          do: why,
          else: "conflicting files: " <> Enum.join(String.split(files, "\n"), ", ")

      {:conflict,
       "the merge of `#{main}` into the work's branch conflicted (#{named}). " <>
         "Merge `#{main}` into your branch, resolve it keeping what both sides mean, and commit."}
    else
      _merged_or_no_main -> root
    end
  end

  defp cut(repo, kind, id, project, at) do
    root = root(repo, id)
    branch = "#{kind}/#{id}"
    mark = copying(repo, id)
    if File.exists?(mark), do: unmake(repo, root, branch)
    File.mkdir_p!(Path.dirname(mark))
    File.write!(mark, "")
    unless at, do: catch_up(repo)
    add = ["worktree", "add", "-b", branch, root | List.wrap(at)]

    # A branch left by a cut cut short (`a branch named ... already exists`): made afresh.
    {:ok, _} =
      with {:error, _} <- git(repo, add) do
        unmake(repo, root, branch)
        git(repo, add)
      end

    here = Path.join(root, project || ".")

    case copy_setup(here) do
      :ok ->
        File.rm(mark)
        root

      {recipe, out, status} ->
        git(repo, ["worktree", "remove", "--force", root])
        git(repo, ["branch", "-D", "#{kind}/#{id}"])
        File.rm(mark)

        missing =
          if missing?(out, recipe), do: "this project has no #{recipe} recipe. "

        {:error,
         "#{missing}`just #{recipe}` failed in #{project || "."} (exit #{status}): #{String.trim(out)}"}
    end
  end

  defp missing?(out, recipe), do: out =~ "does not contain recipe `#{recipe}`"

  # Seen live: an app started from a fresh copy served no stylesheet (app.css 404),
  # since a new worktree has no built assets. After copy-setup, the project's own
  # `just copy-build`, where it has one, builds what its app serves; what that is,
  # is the project's business. A project with no copy-build recipe skips it.
  defp copy_setup(here) do
    run = &cmd("just", [&1], cd: here, stderr_to_stdout: true, env: recipe_env([]))

    with {_out, 0} <- run.("copy-setup") |> failed("copy-setup"),
         {_out, 0} <- run.("copy-build") |> failed("copy-build") do
      :ok
    else
      {"copy-build", out, _status} = failure ->
        if missing?(out, "copy-build"), do: :ok, else: failure

      failure ->
        failure
    end
  end

  defp failed({_out, 0} = passed, _recipe), do: passed
  defp failed({out, status}, recipe), do: {recipe, out, status}

  # The project's own `just copy-teardown`, before its copy is taken away: what
  # copy-setup made for it (a test database) goes with it. One that fails is
  # logged, and the copy is taken away all the same, so none is ever stranded.
  defp teardown(repo, id, project) do
    here = Path.join(root(repo, id), project || ".")

    with true <- File.dir?(here),
         {out, status} when status != 0 <-
           cmd("just", ["copy-teardown"], cd: here, stderr_to_stdout: true, env: recipe_env([])) do
      Logger.warning(
        "[Workflow #{id}] `just copy-teardown` in #{here} failed (exit #{status}); " <>
          "the copy is removed anyway: #{String.trim(out)}"
      )
    end

    :ok
  end

  @doc "Where the worktree checkout for `id` beside `repo` is, or would be."
  @spec root(String.t(), String.t()) :: String.t()
  def root(repo, id), do: "#{repo}-#{id}"

  @doc """
  Nil for a plain name (letters, digits and dashes only), else the refusal naming
  it: the one check on a work id or an inbox name, at every door it enters, since
  each becomes a path, a branch or a checkout folder.
  """
  @spec refused(term()) :: String.t() | nil
  def refused(name) do
    unless is_binary(name) and name =~ ~r/\A[A-Za-z0-9-]+\z/,
      do:
        "Refused: #{inspect(name)} is not a plain name (only letters, digits and dashes). " <>
          "Nothing was made from it."
  end

  @doc """
  Runs `just copy-teardown` in `project` of the worktree checkout made for `id`
  beside `repo`, removes it, and deletes its branch.
  """
  @spec disown(String.t(), String.t(), String.t(), String.t() | nil) :: :ok
  def disown(repo, kind, id, project \\ nil) do
    teardown(repo, id, project)
    git(repo, ["worktree", "remove", root(repo, id)])
    git(repo, ["branch", "-D", "#{kind}/#{id}"])
    prune(repo, id)
  end

  @doc """
  Takes away the worktree checkout made for `id` beside `repo` even with changes
  in it, after `just copy-teardown` there as `disown/4` does, and deletes its
  branch: what stopping a work for good does.
  """
  @spec remove(String.t(), String.t(), String.t(), String.t() | nil) :: :ok
  def remove(repo, kind, id, project \\ nil) do
    teardown(repo, id, project)
    git(repo, ["worktree", "remove", "--force", root(repo, id)])
    git(repo, ["branch", "-D", "#{kind}/#{id}"])
    prune(repo, id)
  end

  # What is the work `id`'s alone under `<git common dir>/workflow`, once it is
  # done or stopped for good: the run folders at each tree its results name, where
  # no other work's results name that tree too. Kept: its conversation file (the evals read it),
  # each tree's `log` (the line its landing or stop was said in) and the results
  # file itself, which holds its stop mark and what `look` and `outcome` read.
  defp prune(repo, id) do
    with {:ok, git_dir} <- git(repo, ~w(rev-parse --path-format=absolute --git-common-dir)) do
      workflow = Path.join(git_dir, "workflow")

      others =
        for file <- Path.wildcard(Path.join(workflow, "*.json")),
            Path.basename(file, ".json") != id,
            tree <- trees(file),
            into: MapSet.new(),
            do: tree

      for tree <- trees(Path.join(workflow, "#{id}.json")),
          not MapSet.member?(others, tree),
          at = Path.join([workflow, "analysis", tree]),
          {:ok, names} <- [File.ls(at)],
          name <- names,
          run = Path.join(at, name),
          File.dir?(run),
          do: File.rm_rf(run)
    end

    :ok
  end

  # The trees a results file keeps what was found at: its keys that are tree ids.
  defp trees(file) do
    with {:ok, json} <- File.read(file),
         {:ok, %{} = kept} <- Jason.decode(json) do
      for {key, %{}} <- kept, key =~ ~r/\A[0-9a-f]{40,64}\z/, do: key
    else
      _none -> []
    end
  end

  @doc """
  Marks the `kind` work for `id` stopped for good, in the git directory of
  `repo` (so the mark outlives its checkout). Unlike `stop/4`, handing it in
  again does not clear it. Kept by kind (issue 08376f0b): seen live, specify
  works stopped under ids that journeys were later queued with, and the loop
  claimed the journeys and would not run them. With no `kind`, as a mark made
  before kinds were kept is, it stops every kind under the id.
  """
  @spec cancel(String.t(), String.t(), String.t() | nil) :: :ok
  def cancel(repo, id, kind \\ nil) do
    update(repo, id, fn kept ->
      kinds =
        case {kept["cancelled"], kind} do
          {_any, nil} -> nil
          {%{"kinds" => [_ | _] = kinds}, kind} -> Enum.uniq(kinds ++ [kind])
          {%{}, _kind} -> nil
          {nil, kind} -> [kind]
        end

      Map.put(kept, "cancelled", %{"at" => now(), "kinds" => kinds})
    end)

    :ok
  end

  @doc """
  Takes back a stop for good (`cancel/3`) of the `kind` work for `id`: one made
  by mistake. A mark kept with no kinds is every kind's, and is taken back whole.
  """
  @spec uncancel(String.t(), String.t(), String.t()) :: :ok
  def uncancel(repo, id, kind) do
    update(repo, id, fn kept ->
      case kept["cancelled"] do
        %{"kinds" => [_ | _] = kinds} = mark ->
          case kinds -- [kind] do
            [] -> Map.delete(kept, "cancelled")
            left -> Map.put(kept, "cancelled", %{mark | "kinds" => left})
          end

        _whole_or_none ->
          Map.delete(kept, "cancelled")
      end
    end)

    :ok
  end

  @doc """
  Whether the `kind` work for `id` was stopped for good (any kind's, with no
  `kind`); false where `dir` is no git checkout.
  """
  @spec cancelled?(String.t() | nil, String.t(), String.t() | nil) :: boolean()
  def cancelled?(dir, id, kind \\ nil) do
    is_binary(dir) and File.dir?(dir) and
      match?({:ok, _}, git(dir, ~w(rev-parse --path-format=absolute --git-common-dir))) and
      case results(dir, id)["cancelled"] do
        %{"kinds" => [_ | _] = kinds} -> is_nil(kind) or kind in kinds
        %{} -> true
        nil -> false
      end
  end

  @doc "The ids of the works that have a copy cut from `repo` (`root/2`); none where it is no git checkout."
  @spec copies(String.t() | nil) :: [String.t()]
  def copies(repo) do
    with true <- is_binary(repo) and File.dir?(repo),
         {:ok, listed} <- git(repo, ~w(worktree list --porcelain)) do
      for "worktree " <> path <- String.split(listed, "\n"),
          String.starts_with?(path, repo <> "-"),
          do: String.replace_prefix(path, repo <> "-", "")
    else
      _none -> []
    end
  end

  @doc """
  The ids of the works stopped for good in `repo` (`cancel/2`); none where it is
  no git checkout.
  """
  @spec cancelled(String.t() | nil) :: [String.t()]
  def cancelled(repo) do
    with true <- is_binary(repo) and File.dir?(repo),
         {:ok, git_dir} <- git(repo, ~w(rev-parse --path-format=absolute --git-common-dir)),
         dir = Path.join(git_dir, "workflow"),
         {:ok, files} <- File.ls(dir) do
      for file <- files,
          Path.extname(file) == ".json",
          {:ok, json} <- [File.read(Path.join(dir, file))],
          {:ok, %{"cancelled" => _}} <- [Jason.decode(json)],
          do: Path.basename(file, ".json")
    else
      _none -> []
    end
  end

  @doc """
  Removes each of `paths` there is in the checkout and commits that removal in
  one commit, or none if none is there.
  """
  @spec remove_files(String.t(), [String.t()], String.t()) :: :ok | :unchanged | {:error, term()}
  def remove_files(root, paths, message) do
    # One change to the main copy's index at a time, as a merge into it takes
    # (`promote/5`), and never left half made. Seen live (2026-12-07): eight
    # works stopped at once, three hit git's index lock, and one removal was
    # left staged and uncommitted: every merge into main then refused to start,
    # and two builds were sent back three times with nothing to change.
    :global.trans({{__MODULE__, root}, self()}, fn -> remove_files(root, paths, message, 5) end)
  end

  defp remove_files(root, paths, message, tries) do
    # One whose removal was left staged before is committed now too.
    present = Enum.filter(paths, &(File.exists?(Path.join(root, &1)) or staged?(root, &1)))

    with false <- present == [],
         {:ok, _removed} <- git(root, ["rm", "-q", "--ignore-unmatch", "--" | present]),
         {:ok, _committed} <- git(root, ["commit", "-m", message, "--" | present]) do
      :ok
    else
      true ->
        :unchanged

      {:error, why} ->
        # Fully undone: nothing staged, the files back as the commit has them.
        git(root, ["reset", "-q", "HEAD", "--" | present])
        git(root, ["checkout", "-q", "HEAD", "--" | present])

        if tries > 1 and why =~ "index.lock" do
          Process.sleep(200)
          remove_files(root, paths, message, tries - 1)
        else
          {:error, why}
        end
    end
  end

  defp staged?(root, path),
    do:
      match?(
        {:ok, "" <> _ = out} when out != "",
        git(root, ["diff", "--cached", "--name-only", "--", path])
      )

  @doc """
  Where work cut from `repo` lands: the repository's primary checkout (the first
  worktree git lists, even when `repo` is a linked worktree of it) and the branch
  it has checked out. `nil` when `repo` is not a git checkout.
  """
  @spec landing(String.t() | nil) :: %{folder: String.t(), branch: String.t()} | nil
  def landing(repo) do
    with true <- is_binary(repo) and (File.dir?(repo) or cloned(repo)),
         {:ok, "worktree " <> listed} <- git(repo, ~w(worktree list --porcelain)),
         folder = listed |> String.split("\n") |> hd(),
         {:ok, branch} <- git(folder, ~w(rev-parse --abbrev-ref HEAD)) do
      %{folder: folder, branch: branch}
    else
      _none -> nil
    end
  end

  @doc """
  The full sha of the commit `at` (the main copy's HEAD where `at` is nil) in
  `repo`'s main copy, fetched from its remotes first (one with no remote fetches
  nothing): `{:ok, sha}`, or `:none` when there is no such commit.
  """
  @spec pinned(String.t() | nil, String.t() | nil) :: {:ok, String.t()} | :none
  def pinned(repo, at) do
    with %{folder: folder} <- landing(repo),
         _fetched <- fetched(folder),
         {:ok, sha} <-
           git(folder, ["rev-parse", "--verify", "--quiet", "#{at || "HEAD"}^{commit}"]) do
      {:ok, sha}
    else
      _none -> :none
    end
  end

  defp fetched(folder) do
    with {:ok, "" <> remotes} when remotes != "" <- git(folder, ["remote"]),
         do: remote_git(folder, ["fetch", "--all", "--quiet"])
  end

  # First setup of a repo the server hosts: no main checkout yet, so it is cloned
  # from the server's clone_url. Anything else (not hosted, no server) clones nothing.
  defp cloned(repo) do
    with false <- File.exists?(repo),
         {:ok, %{clone_url: url, env: env}} <- Workflow.CloneToken.auth(),
         :ok <- File.mkdir_p(Path.dirname(repo)),
         {:ok, _cloned} <- git(Path.dirname(repo), ["clone", "--quiet", url, repo], env: env) do
      true
    else
      _none -> false
    end
  end

  # A git command that reaches the remote: with a hosted repo's token for that one
  # command (`Workflow.CloneToken`), else exactly as it always ran.
  defp remote_git(dir, args) do
    case Workflow.CloneToken.auth() do
      {:ok, %{env: env}} -> git(dir, args, env: env)
      {:ok, nil} -> git(dir, args)
      {:error, why} -> {:error, why}
    end
  end

  @doc "The file `path` as it is at the commit `sha` of `repo`'s main copy (`git show <sha>:<path>`)."
  @spec show(String.t(), String.t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def show(repo, sha, path) do
    with %{folder: folder} <- landing(repo),
         {:ok, "blob"} <- git(folder, ["cat-file", "-t", "#{sha}:#{path}"]) do
      git(folder, ["show", "#{sha}:#{path}"])
    else
      {:error, why} -> {:error, why}
      _none -> {:error, "no file #{path} at #{sha}"}
    end
  end

  @doc "The files directly in the folder `dir` at the commit `sha` of `repo`'s main copy (`git ls-tree`), as paths; none where there is no such folder."
  @spec files(String.t(), String.t(), String.t()) :: [String.t()]
  def files(repo, sha, dir) do
    with %{folder: folder} <- landing(repo),
         {:ok, listed} <- git(folder, ["ls-tree", "--name-only", sha, "--", dir <> "/"]) do
      String.split(listed, "\n", trim: true)
    else
      _none -> []
    end
  end

  @doc "`git diff <old>..<new> -- <path>` in `repo`'s main copy."
  @spec diff(String.t(), String.t(), String.t(), String.t()) :: String.t()
  def diff(repo, old, new, path) do
    with %{folder: folder} <- landing(repo),
         {:ok, diff} <- git(folder, ["diff", "#{old}..#{new}", "--", path]) do
      diff
    else
      _none -> ""
    end
  end

  @doc "Whether the commit `old` comes before the commit `new` in `repo`'s main copy."
  @spec before?(String.t(), String.t(), String.t()) :: boolean()
  def before?(repo, old, new) do
    with %{folder: folder} <- landing(repo),
         {:ok, _ancestor} <- git(folder, ["merge-base", "--is-ancestor", old, new]) do
      old != new
    else
      _none -> false
    end
  end

  @doc """
  Whether the work `kind`/`id` landed: its branch, or a commit of its own (named
  `<kind> <id>: ...`, as its story or issue file's is), is merged in the main
  copy. Stopping a work commits in the main copy too; that commit is not a landing.
  """
  @spec landed?(String.t() | nil, String.t(), String.t()) :: boolean()
  def landed?(repo, kind, id) do
    with %{folder: folder} <- landing(repo) do
      branch_merged?(folder, "#{kind}/#{id}") or commits_merged?(folder, "#{kind} #{id}: ") or
        promoted?(folder, repo, id)
    else
      _none -> false
    end
  end

  # In the main copy's branch, but merged into it: a branch just cut, with no
  # commits of its own, sits on the main branch's own line and has not landed.
  defp branch_merged?(folder, branch) do
    with {:ok, tip} <- git(folder, ["rev-parse", "--verify", "-q", "refs/heads/" <> branch]),
         {:ok, _} <- git(folder, ["merge-base", "--is-ancestor", tip, "HEAD"]),
         {:ok, line} <- git(folder, ~w(rev-list --first-parent HEAD)) do
      tip not in String.split(line, "\n", trim: true)
    else
      _none -> false
    end
  end

  # Seen live: a story whose file was already in the main copy got no commit of
  # its own naming it, and its branch is deleted when it lands, so after a restart
  # it read as never started. The merge promote made is kept in its results file,
  # which pruning keeps: in the main copy's history, the work landed.
  defp promoted?(folder, repo, id) do
    repo
    |> results(id)
    |> Map.values()
    |> Enum.any?(fn
      %{"promote" => %{"status" => "promoted", "commit" => "" <> commit}} ->
        match?({:ok, _}, git(folder, ["merge-base", "--is-ancestor", commit, "HEAD"]))

      _other ->
        false
    end)
  end

  # Merged into it, as branch_merged? asks: an issue's file is committed on the
  # main branch's own line under the same prefix, and that is not a landing.
  defp commits_merged?(folder, prefix) do
    with {:ok, commits} <-
           git(folder, ["log", "-F", "--grep=" <> prefix, "--format=%H %s", "HEAD"]),
         {:ok, line} <- git(folder, ~w(rev-list --first-parent HEAD)) do
      line = String.split(line, "\n", trim: true)

      commits
      |> String.split("\n", trim: true)
      |> Enum.map(&String.split(&1, " ", parts: 2))
      |> Enum.any?(fn [sha, subject] ->
        String.starts_with?(subject, prefix) and
          not String.starts_with?(subject, prefix <> "stopped") and sha not in line
      end)
    else
      _none -> false
    end
  end

  # A git status that never takes the index lock: a read beside another
  # hand-in's add or commit would make that one fail on index.lock.
  @no_lock [env: [{"GIT_OPTIONAL_LOCKS", "0"}]]

  @doc "The snapshot a template decides from, or `:none` outside a git checkout."
  @spec snapshot(String.t(), String.t()) :: map() | :none
  def snapshot(root, id) do
    with {:ok, head} <- git(root, ~w(rev-parse HEAD^{tree})),
         {:ok, "worktree " <> listed} <- git(root, ~w(worktree list --porcelain)),
         main_copy = listed |> String.split("\n") |> hd(),
         {:ok, main} <- git(main_copy, ~w(rev-parse --abbrev-ref HEAD)),
         {:ok, commits} <- git(root, ["rev-list", "--count", "--no-merges", "#{main}..HEAD"]),
         {:ok, status} <- git(root, ~w(status --porcelain), @no_lock) do
      %{
        head: head,
        main: main,
        main_copy: main_copy,
        commits: String.to_integer(commits),
        dirty?: status != "",
        results: results(root, id)
      }
    else
      _no_git -> :none
    end
  end

  @doc "Keeps what `step` found at the checkout's tree as it stands now."
  @spec record(String.t(), String.t(), String.t(), map()) :: :ok
  def record(root, id, step, result) do
    {:ok, head} = git(root, ~w(rev-parse HEAD^{tree}))

    update(
      root,
      id,
      &Map.update(&1, head, %{step => result}, fn at -> Map.put(at, step, result) end)
    )

    # A step's result, or an event, changes the work: its whole picture, to the server.
    Workflow.Report.recorded(root, id)
  end

  @doc """
  Forgets each of `steps` that failed at the checkout's tree as it stands now,
  so it is run there again; once a tree, and the names forgotten are the answer.
  Seen in the first Dioxus drill (2026-12-09): a run that failed under load was
  kept as the tree's result, its coder could not make it fail and changed
  nothing, and the same result sent it back until it waited on its owner.
  """
  @spec retry(String.t(), String.t(), [String.t()]) :: [String.t()]
  def retry(root, id, steps) do
    with {:ok, head} <- git(root, ~w(rev-parse HEAD^{tree})),
         %{} = at <- update(root, id, & &1)[head],
         false <- Map.has_key?(at, "retried"),
         [_ | _] = failed <-
           Enum.filter(steps, &match?(%{"status" => "failed"}, at[&1])) do
      update(root, id, &Map.put(&1, head, at |> Map.drop(failed) |> Map.put("retried", failed)))
      failed
    else
      _none -> []
    end
  end

  @doc "The commit the checkout is at, or nil where it has none."
  @spec commit(String.t()) :: String.t() | nil
  def commit(root) do
    case git(root, ~w(rev-parse HEAD)) do
      {:ok, commit} -> commit
      _none -> nil
    end
  end

  @doc """
  Keeps the work as it was handed in, beside its results, less the `agent` and
  `agents` entries, since either may carry a provider's key. A work handed in
  again replaces what was kept, and is no longer stopped.
  """
  @spec keep(String.t(), String.t(), map()) :: :ok
  def keep(root, id, work) do
    update(root, id, fn found ->
      found
      # A run's send-backs are kept in flight only: a work handed in again counts afresh.
      |> Map.put("work", Map.drop(work, ["agent", "agents", "bounces", "sent_back_at", "said"]))
      |> Map.delete("stopped")
    end)

    :ok
  end

  @doc """
  Forgets the `run` and `certify` results kept for the checkout's current tree,
  and the work's `stopped`, so a work handed in again at an unchanged tree runs
  its checks afresh (seen live: a failure from a missing .env.test, fixed, came
  back every hand-in). Nothing is done outside a git checkout.
  """
  @spec afresh(String.t(), String.t()) :: :ok
  def afresh(root, id) do
    with true <- is_binary(root) and File.dir?(root),
         {:ok, _git_dir} <- git(root, ~w(rev-parse --path-format=absolute --git-common-dir)),
         {:ok, tree} <- git(root, ~w(rev-parse HEAD^{tree})) do
      update(root, id, fn found ->
        found
        |> Map.delete("stopped")
        |> then(fn kept ->
          case kept[tree] do
            %{} = at -> Map.put(kept, tree, Map.drop(at, ["run", "certify"]))
            _none -> kept
          end
        end)
      end)
    end

    :ok
  end

  @doc """
  Forgets everything kept for the work at any tree, and the work's
  `stopped`: for a work the server hands out anew, whose copy is cut at a tree
  an earlier run of it ended at. Seen live (2026-12-07): a plan handed in again
  while main had not moved found its own "promoted" at that tree, so its
  architect was never asked and it was done in 17 seconds.
  """
  @spec anew(String.t(), String.t()) :: :ok
  def anew(root, id) do
    with true <- is_binary(root) and File.dir?(root),
         {:ok, _tree} <- git(root, ~w(rev-parse HEAD^{tree})) do
      # At every tree: a landed work is known by a "promoted" at any of them.
      update(root, id, fn kept ->
        kept
        |> Map.delete("stopped")
        |> Map.reject(fn {key, _at} -> key =~ ~r/\A[0-9a-f]{40,64}\z/ end)
      end)
    end

    :ok
  end

  @doc "When the work was resumed in the last hour, oldest first, in seconds."
  @spec resumes(String.t(), String.t()) :: [integer()]
  def resumes(root, id) do
    now = System.os_time(:second)
    Enum.filter(results(root, id)["resumed"] || [], &(now - &1 < 3600))
  end

  @doc "Keeps that the work was resumed now."
  @spec resumed(String.t(), String.t()) :: :ok
  def resumed(root, id) do
    kept = resumes(root, id) ++ [System.os_time(:second)]
    update(root, id, &Map.put(&1, "resumed", kept))
    :ok
  end

  @held "held by the server"

  @doc """
  Keeps that the server holds the work for `id` (its `hold` event), in the git
  directory of `repo`, until `release/2`.
  """
  @spec hold(String.t(), String.t(), String.t() | nil) :: :ok
  def hold(repo, id, note) do
    update(repo, id, &Map.put(&1, "held", %{"note" => note, "at" => now()}))
    :ok
  end

  @doc "Why the server holds the work for `id`, in words, or nil while it does not."
  @spec held(String.t() | nil, String.t()) :: String.t() | nil
  def held(dir, id) do
    with true <- is_binary(dir) and File.dir?(dir),
         {:ok, _git_dir} <- git(dir, ~w(rev-parse --path-format=absolute --git-common-dir)),
         %{"held" => %{} = held} <- results(dir, id) do
      Enum.join([@held | List.wrap(held["note"])], ": ")
    else
      _not_held -> nil
    end
  end

  @doc "Forgets the server's hold on the work for `id`, and the stop it was kept at for it."
  @spec release(String.t(), String.t()) :: :ok
  def release(repo, id) do
    update(repo, id, fn kept ->
      case kept do
        %{"stopped" => %{"reason" => @held <> _}} -> Map.drop(kept, ["held", "stopped"])
        kept -> Map.delete(kept, "held")
      end
    end)

    :ok
  end

  @doc "Keeps why the loop gave up on the work at `step`, until it is handed in again."
  @spec stop(String.t(), String.t(), String.t(), String.t()) :: :ok
  def stop(root, id, step, reason) do
    stopped = %{"step" => step, "reason" => reason, "at" => now()}
    update(root, id, &Map.put(&1, "stopped", stopped))
    :ok
  end

  @doc "Why the loop gave up on the work, or `nil` while it has not."
  @spec stopped(String.t(), String.t()) :: map() | nil
  def stopped(root, id), do: root |> results(id) |> Map.get("stopped")

  @doc "Keeps what the work's owner said to it, beside its results, until an agent's next turn takes it."
  @spec say(String.t(), String.t(), String.t()) :: :ok
  def say(root, id, said) do
    update(root, id, &Map.update(&1, "said", [said], fn was -> was ++ [said] end))
    :ok
  end

  @doc """
  Keeps the owner's rejection note beside the work's results, under no tree, so
  it outlives a merge or a commit, until `answered/2` says the coder has had it.
  """
  @spec reject(String.t(), String.t(), String.t()) :: :ok
  def reject(root, id, note) do
    update(root, id, &Map.put(&1, "rejected", note))
    :ok
  end

  @doc "Forgets the owner's rejection note: the coder has had a turn with it."
  @spec answered(String.t(), String.t()) :: :ok
  def answered(root, id) do
    update(root, id, &Map.delete(&1, "rejected"))
    :ok
  end

  @doc "`say/3` for a work with a checkout at `root`, as POST /work/say does; `:none` with none."
  @spec say_to(String.t(), String.t(), String.t()) :: :ok | :none | term()
  def say_to(root, id, said) do
    with true <- File.dir?(root) or :none,
         %{} <- snapshot(root, id),
         do: say(root, id, said)
  end

  @doc "Everything said to the work since it was last taken, and forgets it, so each is said once."
  @spec heard(String.t(), String.t()) :: [String.t()]
  def heard(root, id) do
    root |> update(id, &Map.delete(&1, "said")) |> Map.get("said", [])
  end

  @earlier "(Said earlier, while another agent had the work; you have not been shown it.) "

  @doc """
  `heard/2` for the agent `actor`: what was said since the work was last taken,
  and before that whatever was said while another agent had the work and this
  one has not been shown, marked as said earlier. Each agent is shown each
  thing once; the last ten are kept for the agents yet to see them.

  Seen live (2026-12-07): the owner told a reviewer to hold a build, then
  withdrew it three times while the work was with its coder. Only the coder was
  shown the withdrawals, and the reviewer failed four passes on the hold.
  """
  @spec heard(String.t(), String.t(), atom() | String.t()) :: [String.t()]
  def heard(root, id, actor) do
    actor = to_string(actor)

    was =
      update(root, id, fn found ->
        fresh = for text <- Map.get(found, "said", []), do: %{"text" => text, "heard" => [actor]}

        kept =
          for %{"heard" => heard} = one <- Map.get(found, "said_kept", []),
              do: %{one | "heard" => Enum.uniq([actor | heard])}

        found |> Map.delete("said") |> Map.put("said_kept", Enum.take(kept ++ fresh, -10))
      end)

    earlier =
      for %{"text" => text, "heard" => heard} <- Map.get(was, "said_kept", []),
          actor not in heard,
          do: @earlier <> text

    earlier ++ Map.get(was, "said", [])
  end

  @doc "Writes each `{path, content}` and commits those that changed in one commit, or none if none did."
  @spec commit_files(String.t(), [{String.t(), String.t()}], String.t()) ::
          :ok | :unchanged | {:error, term()}
  def commit_files(root, files, message) do
    # One write and commit at a time in a checkout: two works handed in at once
    # collided on git's index lock, and the second's file went unrecorded. The
    # lock is the checkout, as `promote/2`'s is; the id's second part is who asks.
    :global.trans({{__MODULE__, root}, self()}, fn -> commit_files!(root, files, message) end)
  end

  defp commit_files!(root, files, message) do
    # Unchanged only when committed as it is: a file left written by a failed
    # commit is committed now.
    changed =
      Enum.reject(files, fn {path, content} ->
        File.read(Path.join(root, path)) == {:ok, content} and not changed?(root, path)
      end)

    paths = Enum.map(changed, &elem(&1, 0))

    with false <- changed == [],
         :ok <- write_all(root, changed),
         {:ok, _added} <- git(root, ["add", "--" | paths]),
         {:ok, _committed} <- git(root, ["commit", "-m", message, "--" | paths]) do
      :ok
    else
      true -> :unchanged
      {:error, why} -> {:error, why}
    end
  end

  defp write_all(root, files) do
    Enum.reduce_while(files, :ok, fn {path, content}, :ok ->
      file = Path.join(root, path)

      case File.mkdir_p(Path.dirname(file)) do
        :ok ->
          case File.write(file, content) do
            :ok -> {:cont, :ok}
            error -> {:halt, error}
          end

        error ->
          {:halt, error}
      end
    end)
  end

  @doc "The output of `git status --short` in the checkout, as git gives it."
  @spec status(String.t()) :: String.t()
  def status(root) do
    {out, _status} =
      cmd("git", ~w(status --short), [cd: root, stderr_to_stdout: true] ++ @no_lock)

    out
  end

  @doc "Whether `path` in the checkout has changes not yet committed."
  @spec changed?(String.t(), String.t()) :: boolean()
  def changed?(root, path) do
    # Its output alone: git warns on stderr of a directory not there yet.
    case cmd("git", ["status", "--porcelain", "--", path], [cd: root] ++ @no_lock) do
      {"", 0} -> false
      _changed -> true
    end
  end

  @doc "The checkout's changed paths when every one is tracked and named in .gitignore, else `[]`."
  @spec ignored_changes(String.t()) :: [String.t()]
  def ignored_changes(root) do
    # Its output untrimmed: each line's path starts at the fourth character.
    with {status, 0} <- cmd("git", ~w(status --porcelain), [cd: root] ++ @no_lock),
         {:ok, ignored} <- git(root, ~w(ls-files -c -i --exclude-standard)),
         changed =
           status |> String.split("\n", trim: true) |> Enum.map(&String.slice(&1, 3..-1//1)),
         true <- changed != [] and changed -- String.split(ignored, "\n") == [] do
      changed
    else
      _other -> []
    end
  end

  @doc "The work last kept for `id`, as it was handed in, or `%{}` before one is."
  @spec kept(String.t(), String.t()) :: map()
  def kept(root, id), do: root |> results(id) |> Map.get("work", %{})

  @doc """
  The story and journey files work `id` promoted, read from the results kept
  for repository or checkout `dir`: they outlive the work's checkout.
  """
  @spec written(Path.t(), String.t()) :: [String.t()]
  def written(dir, id) do
    dir
    |> results(id)
    |> Map.values()
    |> Enum.flat_map(fn
      %{"promote" => %{"written" => [_ | _] = written}} -> written
      _other -> []
    end)
    |> Enum.uniq()
  end

  @doc """
  What a work that ended done left, read from its results beside `dir` (its
  checkout, or the repository it was cut from): the last decision note, the
  reviewer's where there is one, and the commit it landed as with git's
  shortstat line for it, or nil where nothing landed.
  """
  @spec outcome(String.t(), String.t()) :: %{
          note: String.t() | nil,
          gaps: [String.t()],
          landed: {String.t(), String.t() | nil} | nil
        }
  def outcome(dir, id) do
    # The tree results only: each value a step's result.
    trees =
      dir
      |> results(id)
      |> Map.values()
      |> Enum.filter(&(is_map(&1) and Enum.all?(Map.values(&1), fn r -> is_map(r) end)))

    last =
      Enum.max_by(
        trees,
        &{Map.has_key?(&1, "promote"), get_in(&1, ["by", "at"]) || ""},
        fn -> %{} end
      )

    by = get_in(last, ["by", "step"])
    note = get_in(last, ["review", "note"]) || (by && get_in(last, [by, "note"]))

    landed =
      case last["promote"] do
        %{"status" => "promoted", "commit" => commit} ->
          with %{folder: folder} <- landing(dir),
               {:ok, stat} <- git(folder, ["diff", "--shortstat", commit <> "^1", commit]) do
            {commit, stat}
          else
            _none -> {commit, nil}
          end

        _not_landed ->
          nil
      end

    %{note: note, gaps: List.wrap(get_in(last, ["review", "gaps"])), landed: landed}
  end

  @doc """
  The last `n` step results kept for work `id` beside `dir` (its checkout, or
  the repository it was cut from), newest tree first and, in each tree, the step
  that decided it first: `{step, result}`. None outside a git checkout.
  """
  @spec reports(String.t(), String.t(), pos_integer()) :: [{String.t(), map()}]
  def reports(dir, id, n) do
    if is_binary(dir) and File.dir?(dir) and match?({:ok, _}, git(dir, ~w(rev-parse --git-dir))) do
      dir
      |> results(id)
      |> Map.values()
      |> Enum.filter(&(is_map(&1) and Enum.all?(Map.values(&1), fn r -> is_map(r) end)))
      |> Enum.sort_by(&(get_in(&1, ["by", "at"]) || ""), :desc)
      |> Enum.flat_map(fn tree ->
        by = get_in(tree, ["by", "step"])

        tree
        |> Enum.filter(fn {_step, result} -> Map.has_key?(result, "status") end)
        |> Enum.sort_by(fn {step, _result} -> step != by end)
      end)
      |> Enum.take(n)
    else
      []
    end
  end

  @doc "The output of `git diff --stat <main>...HEAD` for the checkout."
  @spec diff_stat(String.t(), String.t()) :: String.t()
  def diff_stat(root, main) do
    {:ok, out} = git(root, ["diff", "--stat", "#{main}...HEAD"])
    out
  end

  @doc "The output of `git diff <a> <b> --stat -- <paths>` for the checkout."
  @spec diff_stat(String.t(), String.t(), String.t(), String.t() | [String.t()]) :: String.t()
  def diff_stat(root, a, b, paths) do
    {:ok, out} = git(root, ["diff", a, b, "--stat", "--"] ++ List.wrap(paths))
    out
  end

  @doc """
  Whether none of the paths that differ between `tree` and HEAD is one the work
  changes against `main` (`git diff <main>...HEAD`): what came in since was main's.
  False where either cannot be read.
  """
  @spec only_main_since?(String.t(), String.t(), String.t()) :: boolean()
  def only_main_since?(root, tree, main) do
    with {:ok, since} <- git(root, ["diff", "--name-only", tree, "HEAD"]),
         {:ok, own} <- git(root, ["diff", "--name-only", "#{main}...HEAD"]) do
      MapSet.disjoint?(MapSet.new(String.split(since)), MapSet.new(String.split(own)))
    else
      _unread -> false
    end
  end

  @doc """
  Whether everything the branch did is on `main` already: its own commits change
  some path besides `except` (its story file), yet merging it into `main` would
  change none. Seen live: three works sent back eight times each by review, other
  works having landed the same features. `%{main: sha, by: "<sha> <subject>"}`,
  `by` the main commit that last touched what the branch changed; nil otherwise,
  for a branch that did nothing yet, one whose own commits undo each other, one
  that conflicts, or one unread.
  """
  @spec on_main(String.t(), String.t(), [String.t()]) :: %{main: String.t(), by: String.t()} | nil
  def on_main(root, main, except \\ []) do
    with {:ok, touched} <-
           git(root, ["log", "--no-merges", "--name-only", "--format=", "#{main}..HEAD"]),
         [_ | _] = paths <- Enum.uniq(String.split(touched, "\n", trim: true)) -- except,
         {:ok, merged} <- git(root, ["merge-tree", "--write-tree", main, "HEAD"]),
         [tree | _] <- String.split(merged, "\n"),
         {:ok, left} <- git(root, ["diff", "--name-only", main, tree]),
         [] <- String.split(left, "\n", trim: true) -- except,
         true <- Enum.any?(paths, &changed_by_branch?(root, main, &1)),
         {:ok, sha} <- git(root, ["rev-parse", "--short", main]),
         {:ok, by} <- git(root, ["log", "-1", "--format=%h %s", main, "--" | paths]) do
      %{main: sha, by: by}
    else
      _not_on_main -> nil
    end
  end

  # Whether the branch's own commits left `path` other than they found it. Seen
  # live: a coder committed a change and reverted it, the branch came to nothing,
  # and it was closed as landed by an unrelated commit on main.
  defp changed_by_branch?(root, main, path) do
    with {:ok, own} <-
           git(root, ["log", "--no-merges", "--format=%H", "#{main}..HEAD", "--", path]),
         [last | _] = commits <- String.split(own, "\n", trim: true) do
      blob(root, "#{List.last(commits)}^:#{path}") != blob(root, "#{last}:#{path}")
    else
      _unread -> false
    end
  end

  # The file's content id at a commit, nil where it is not there.
  defp blob(root, spec) do
    case git(root, ["rev-parse", "--verify", "--quiet", spec]) do
      {:ok, id} when id != "" -> id
      _absent -> nil
    end
  end

  @doc """
  Merges the main copy's branch, then analyses `dir` of the checkout with the
  recipe certify, for the work `id` (see `analyse/6`).
  """
  @spec certify(String.t(), map(), String.t() | nil, String.t()) :: map()
  def certify(root, %{main: main}, dir, id) do
    case merge_main(root, main, dir) do
      {:ok, _merged} ->
        analyse(root, dir, "certify", [], nil, "certify/#{id}")

      {:error, conflict} ->
        git(root, ~w(merge --abort))
        failed("Merging `#{main}` conflicts: #{conflict} Merge it, resolve, and commit.")
    end
  end

  @doc """
  The plugins' own checks for a work of `kind` (`Workflow.Plugin.checks/1`), run
  with `sh` in `dir` of the checkout once certify passed there, in order, with
  the plugins' env, the main branch as `WORKFLOW_MAIN` and the work's id as
  `WORKFLOW_WORK`: `passed` when every one exits 0, else failed with the first
  red one's output as the note.
  """
  @spec checks(
          String.t(),
          String.t() | nil,
          String.t(),
          String.t() | nil,
          map(),
          String.t() | nil
        ) ::
          map()
  def checks(root, dir, main, kind, passed, id \\ nil) do
    project = Path.join(root, dir || ".")
    env = recipe_env([{"WORKFLOW_MAIN", main}] ++ if(id, do: [{"WORKFLOW_WORK", id}], else: []))

    Enum.find_value(Workflow.Plugin.checks(kind), passed, fn script ->
      case cmd("sh", [script], cd: project, stderr_to_stdout: true, env: env) do
        {_out, 0} -> nil
        {out, _red} -> Map.merge(passed, %{"status" => "failed", "note" => note(out)})
      end
    end)
  end

  @doc "Analyses `dir` of the checkout as it stands, with the recipe run, for the work `id`."
  @spec test(String.t(), String.t() | nil, String.t()) :: map()
  def test(root, dir, id), do: analyse(root, dir, "run", [], nil, "run/#{id}")

  @doc """
  Latches a story's enforced scenarios, or a journey's stages, in the work's
  copy as its build starts: the project's own `just latch <kind> <file name>`
  (`story` or `journey`), and the file it
  changed committed as `latch <name>`, so certify fails until each enforced
  scenario has its test (John, 2026-12-07). The merge lands that one change
  (`relatch/3`). Nothing for a work of another kind, one with no file here, a
  project with no such recipe, or a file with nothing to latch.
  """
  @spec latch(String.t(), map()) :: :ok
  def latch(root, %{"kind" => kind} = work) when kind in ["story", "journey"] do
    path = Workflow.StoryFile.located(work, root)
    name = Path.basename(path, ".yml")
    here = Path.join(root, work["project"] || ".")

    # A journey kept as a story file (an older project's) has no stages file to latch.
    with true <- File.exists?(Path.join(root, path)),
         true <- kind == "story" or path =~ ~r{(^|/)journeys/[^/]+$},
         {_out, 0} <-
           cmd("just", ["latch", kind, name],
             cd: here,
             stderr_to_stdout: true,
             env: recipe_env([])
           ),
         {:ok, changed} when changed != "" <- git(root, ["status", "--porcelain", "--", path]),
         {:ok, _added} <- git(root, ["add", "--", path]),
         {:ok, _made} <- git(root, ["commit", "-q", "-m", "latch #{name}", "--", path]) do
      Logger.info("[Workflow #{work["id"]}] latched #{path}")
    else
      {out, status} when is_integer(status) ->
        unless missing?(out, "latch"),
          do: Logger.warning("[Workflow #{work["id"]}] just latch failed: #{String.trim(out)}")

      _nothing ->
        :ok
    end

    :ok
  end

  def latch(_root, _work), do: :ok

  @doc """
  Runs the project's demo, as `just demo <dir>` into the `demo` folder of the tree's
  analysis directory, the way certify is run, with the evidence context
  `demo/<work id>`: the evidence it leaves is sent up as certify's is, and the
  screenshots it leaves in its folder are sent up as the work's slides
  (`Workflow.Upload.slides/5`). A project with no `demo` recipe has no demo:
  `%{"status" => "none"}`, which sends a journey back to its coder to make one
  (`Workflow.Journey`).
  """
  @spec demo(String.t(), String.t() | nil, String.t()) :: map()
  def demo(root, dir, id) do
    project = Path.join(root, dir || ".")
    started = now()

    case cmd("just", ["--show", "demo"], cd: project, stderr_to_stdout: true) do
      {_shown, 0} ->
        found = analyse(root, dir, "demo", [], "demo", "demo/#{id}")

        # Seen live (2026-12-11): a demo left five screenshots in its folder and
        # its owner's page showed none: only the evidence folder went up.
        with %{"status" => "passed", "dir" => shots} <- found,
             {:ok, tree} <- git(root, ~w(rev-parse HEAD^{tree})),
             {:ok, commit} <- git(root, ~w(rev-parse HEAD)) do
          Workflow.Upload.slides(project, shots, "demo/#{id}", id, %{
            tree: tree,
            commit: commit,
            started: started,
            finished: now()
          })
        end

        found

      _no_recipe ->
        %{"status" => "none"}
    end
  end

  @doc """
  Runs `just <recipe> <folder>` in `dir` of the checkout and answers by its exit:
  passed, or failed with the end of what it printed as the note. The folder
  (`<git common dir>/workflow/analysis/<tree>/<recipe>`, or `into` there) is the
  recipe's to leave files in, and comes back as `dir`. The loop reads nothing in it.

  With a `context` (`certify/<work id>`, `run/<work id>`, `demo/<work id>`), the recipe is also
  given EVIDENCE_CONTEXT as that and one EVIDENCE_CORRELATION uuid, and the
  evidence it leaves in the project is sent up afterwards (`Workflow.Upload`).
  """
  @spec analyse(
          String.t(),
          String.t() | nil,
          String.t() | [String.t()],
          [{String.t(), String.t()}],
          String.t() | nil,
          String.t() | nil
        ) :: map()
  def analyse(root, dir, recipe, env \\ [], into \\ nil, context \\ nil) do
    dir_analysis = analysis_dir(root)
    args = List.wrap(recipe)
    target = Path.join(dir_analysis, into || hd(args))
    project = Path.join(root, dir || ".")
    started = System.monotonic_time(:millisecond)
    File.mkdir_p!(target)

    {output, status} =
      cmd("just", args ++ [target],
        cd: project,
        stderr_to_stdout: true,
        env: recipe_env(Workflow.Upload.env(context) ++ env)
      )

    if context, do: Workflow.Upload.upload(project)

    took_ms = System.monotonic_time(:millisecond) - started
    line = "just #{Enum.join(args, " ")}: exit #{status} in #{took_ms}ms"
    Logger.info("[Workflow] #{line} in #{project}")
    log(Path.join(dir_analysis, "log"), line)

    if status == 0,
      do: %{"status" => "passed", "dir" => target},
      else: %{"status" => "failed", "note" => failure(output, target), "dir" => target}
  end

  # Seen in the auction drill (2026-12-07): a recipe that keeps its results in
  # its folder printed only `just`'s own last line, and the coder was told
  # "recipe `run` failed" with no test named. The folder is said, so it is read.
  #
  # Seen in the first Dioxus drill (2026-12-09): the end of what a run printed
  # named the failing test and not its error, which was further up. What the
  # note cuts off is kept whole in the folder, and said.
  defp failure(output, target) do
    left =
      case File.ls(target) do
        {:ok, [_ | _] = files} ->
          "\n\nWhat it left is in #{target} (#{files |> Enum.sort() |> Enum.take(12) |> Enum.join(", ")}): " <>
            "read the results there for which tests failed and why."

        _nothing ->
          ""
      end

    whole = String.replace_invalid(output)
    said = note(output)

    cut =
      if said != whole do
        File.write!(Path.join(target, "output.log"), whole)

        "\n\nThat is only the end of what it printed. All of it is in " <>
          "#{target}/output.log: read the failing tests' errors there."
      else
        ""
      end

    said <> cut <> left
  end

  # What a recipe the loop runs is given: the call's own `env`, and the plugin's
  # (`Workflow.Plugin.env/0`, as each agent's shell has), so a project's recipes
  # can find it. Not set with no plugin.
  defp recipe_env(env), do: Workflow.Plugin.env() ++ env

  @doc """
  The path of the work's log at the tree the checkout is at now: `log` in the
  tree's analysis directory, beside what its recipes left. Nil where
  there is no checkout or no git.
  """
  @spec log(String.t()) :: String.t() | nil
  def log(root) do
    with true <- File.dir?(root),
         {:ok, git_dir} <- git(root, ~w(rev-parse --path-format=absolute --git-common-dir)),
         {:ok, tree} <- git(root, ~w(rev-parse HEAD^{tree})) do
      Path.join([git_dir, "workflow", "analysis", tree, "log"])
    else
      _none -> nil
    end
  end

  @doc "Appends `line` to the log at `path`, with the time it is written."
  @spec log(String.t(), String.t()) :: :ok
  def log(path, line) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "#{now()} #{line}\n", [:append])
  end

  defp analysis_dir(root) do
    {:ok, git_dir} = git(root, ~w(rev-parse --path-format=absolute --git-common-dir))
    {:ok, tree} = git(root, ~w(rev-parse HEAD^{tree}))
    Path.join([git_dir, "workflow", "analysis", tree])
  end

  @doc "The time now, in UTC, as ISO 8601: the one clock every result and log line is stamped by."
  @spec now() :: String.t()
  def now, do: DateTime.utc_now() |> DateTime.to_iso8601()

  defp failed(note), do: %{"status" => "failed", "note" => note}

  @doc """
  Merges the checkout's commit into the main copy, as one merge commit; the
  "pushed" said for it names the landing work, `id`. `trailers` end the merge
  commit's message: a record in the main copy's history that no later commit
  can take back (a journey's `Demo-Approved: <id>`).

  Story and journey files are the product manager's, whose own works say so
  with `product`: any other work's merge keeps each as the main copy has it.
  """
  @spec promote(String.t(), map(), String.t() | nil, [String.t()], boolean()) :: map()
  def promote(root, %{main_copy: main_copy}, id \\ nil, trailers \\ [], product \\ false) do
    # The commit, not the branch: a detached checkout has no branch to name.
    {:ok, commit} = git(root, ~w(rev-parse HEAD))

    # One merge at a time into the main copy: two works can finish together.
    # The lock is the main copy; the id's second part is who asks for it.
    :global.trans({{__MODULE__, main_copy}, self()}, fn ->
      push = Workflow.Project.get(:push, %{})
      remote = push["remote"] || "origin"
      branch = push["branch"] || "dev"
      {:ok, before} = git(main_copy, ~w(rev-parse HEAD))

      with :ok <- follow(main_copy, remote, branch),
           :ok <- clean_index(main_copy),
           nil <- unpushed_gitlink(root, "HEAD", commit, main_copy) do
        kept = if product, do: [], else: story_files(main_copy, commit)
        land(main_copy, commit, remote, branch, before, id, trailers, kept)
      end
    end)
  end

  @doc """
  Why the work's `commit` is not landed over `base` for a submodule: it moves a
  submodule's gitlink to a commit the submodule's remote does not have, or nil.
  Seen live (2026-12-08, the Ash auction drill): a journey committed inside the
  project's `spec` submodule in its copy, its landing moved main's gitlink to
  that commit, which only that copy held, and every copy cut afterwards failed
  `git submodule update` with "not our ref". The diff is read in `repo` (the
  main copy), the submodule in the work's `root`.
  """
  @spec unpushed_gitlink(String.t(), String.t(), String.t(), String.t()) :: map() | nil
  def unpushed_gitlink(root, base, commit, repo \\ nil) do
    raw =
      case git(repo || root, ["diff", "--raw", "--no-abbrev", "#{base}...#{commit}"]) do
        {:ok, raw} -> raw
        _unread -> ""
      end

    moved =
      for line <- String.split(raw, "\n", trim: true),
          [_, sha, path] <- [
            Regex.run(~r/^:\d{6} 160000 \S+ ([0-9a-f]{40,64}) [AM]\t(.+)$/, line)
          ],
          sub = Path.join(root, path),
          File.exists?(Path.join(sub, ".git")),
          not on_remote?(sub, sha),
          do: {path, sha}

    case moved do
      [] ->
        nil

      [{path, sha} | _] ->
        %{
          "status" => "refused",
          "note" =>
            "It moves the submodule `#{path}` to commit #{sha}, which that submodule's " <>
              "remote does not have: it exists only in this copy, and every copy made after " <>
              "the landing would fail to fetch it. Nothing was landed. If the change inside " <>
              "`#{path}` is not yours to make, put the submodule back as the main copy has " <>
              "it (`git -C #{path} checkout <its commit on main>`, then commit `#{path}`). " <>
              "If it is, push that commit to the submodule's remote first (`git -C #{path} " <>
              "push origin #{sha}:refs/heads/<branch>`), then pass again."
        }
    end
  end

  # Fetched first: a commit pushed from elsewhere is on the remote and not yet known here.
  defp on_remote?(sub, sha) do
    git(sub, ~w(fetch --quiet --all))

    match?({:ok, "" <> refs} when refs != "", git(sub, ["branch", "-r", "--contains", sha]))
  end

  # A change left staged in the main copy stops git starting any merge there,
  # and nothing the work's coder does in its branch changes that: the work is
  # stopped with the reason, said once, not sent back. Seen live (2026-12-07):
  # two builds were sent back three times each over a removal a stop left staged.
  defp clean_index(main_copy) do
    case git(main_copy, ~w(diff --cached --name-only)) do
      {:ok, ""} ->
        :ok

      {:ok, staged} ->
        %{
          "status" => "conflicted",
          "note" =>
            "blocked on the main copy, not on this work: #{main_copy} has changes staged " <>
              "and not committed (#{staged |> String.split("\n") |> Enum.join(", ")}), so no " <>
              "merge into it can start. Commit or unstage them there, then resume this work."
        }

      _unread ->
        :ok
    end
  end

  # Story and journey files are the product manager's: a work is built from the
  # one in the repository, and its merge keeps every one as the main copy has
  # it, whatever the work did to it (John, 2026-12-05). These are the ones the
  # work changed. Refusing them instead was tried and taken out on 2026-12-03:
  # a work went (promote refused, revert, review failed, restore) in a circle.
  defp story_files(main_copy, commit) do
    names =
      case git(main_copy, ["diff", "--name-only", "HEAD...#{commit}"]) do
        {:ok, names} -> names
        # Unread (no common history): `land/8` says why the merge cannot be made.
        _unread -> ""
      end

    for name <- String.split(names, "\n", trim: true),
        name =~ ~r{(^|/)(\.code_my_spec/(stories|journeys)|stories)/[^/]+\.yml$},
        do: name
  end

  # The merge, with `kept` left as the main copy has them: put back where it has
  # the file, taken out where it has none. A conflict in any other file stands.
  defp merge(main_copy, commit, message, []),
    do: git(main_copy, ["merge", "--no-ff"] ++ message ++ [commit])

  defp merge(main_copy, commit, message, kept) do
    merged = git(main_copy, ["merge", "--no-ff", "--no-commit", commit])

    stops =
      for path <- kept do
        case git(main_copy, ["cat-file", "-e", "HEAD:" <> path]) do
          {:ok, _there} ->
            git(main_copy, ["checkout", "HEAD", "--", path])
            relatch(main_copy, commit, path)

          _none ->
            git(main_copy, ["rm", "-q", "-f", "--ignore-unmatch", "--", path])
        end
      end

    stop = Enum.find(stops, &match?({:stop, _note}, &1))

    case git(main_copy, ~w(diff --name-only --diff-filter=U)) do
      _any when stop != nil ->
        stop

      {:ok, ""} ->
        Logger.info(
          "[Workflow] the merge of #{commit} keeps the main copy's #{Enum.join(kept, ", ")}"
        )

        git(main_copy, ["commit", "-q"] ++ message)

      _unmerged ->
        with {:ok, _clean} <- merged, do: {:error, "the merge was left with conflicts"}
    end
  end

  # The one change to a story or journey file a work lands: the latch the loop
  # put on it when its build started (`latch/2`), each a commit of its own that
  # adds `latch: true` lines and nothing else. Those changes are made again on
  # the main copy's file, oldest first. `{:stop, note}` where one no longer
  # applies: the file changed on main since, and landing it unlatched would
  # land a build nothing holds to it (2026-12-07).
  defp relatch(main_copy, commit, path) do
    name = Path.basename(path, ".yml")
    find = ["log", "--reverse", "--format=%H", "--fixed-strings", "--grep=latch #{name}"]

    case git(main_copy, find ++ ["HEAD..#{commit}", "--", path]) do
      {:ok, shas} ->
        shas
        |> String.split("\n", trim: true)
        |> Enum.reduce_while(:ok, fn sha, :ok ->
          case relatched(main_copy, sha, path) do
            :ok -> {:cont, :ok}
            stop -> {:halt, stop}
          end
        end)

      _unread ->
        :ok
    end
  end

  defp relatched(main_copy, sha, path) do
    patch = Path.join(System.tmp_dir!(), "latch-#{System.unique_integer([:positive])}.patch")
    git(main_copy, ["diff", "--full-index", "--output=#{patch}", "#{sha}^", sha, "--", path])

    result =
      with {:ok, text} <- File.read(patch),
           true <- latch_only?(text),
           {:error, why} <- git(main_copy, ["apply", "--3way", "--index", patch]) do
        {:stop,
         "#{path} changed on the main copy since this build started, so the latch put on it " <>
           "then no longer applies (#{String.slice(why, 0, 200)}). Nothing was landed. Hand " <>
           "the work in again: it takes the file as it is now and is latched afresh."}
      else
        _applied_or_not_a_latch -> :ok
      end

    File.rm(patch)
    result
  end

  # Only added `latch: true` lines: a commit that merely carries the latch's name is no latch.
  defp latch_only?(patch) do
    changed =
      for line <- String.split(patch, "\n"),
          line =~ ~r/^[+-]/ and not (line =~ ~r/^(\+\+\+|---) /),
          do: line

    changed != [] and Enum.all?(changed, &(&1 =~ ~r/^\+\s*latch: true\s*$/))
  end

  # Takes the remote branch's new commits into the main copy before a work
  # merges, so the push after it is a fast-forward. No such remote, or no such
  # branch on it yet, takes nothing: only a merge left in conflict has one to
  # abort. A conflict is aborted and stops the work.
  defp follow(main_copy, remote, branch) do
    with {:ok, _url} <- git(main_copy, ["remote", "get-url", remote]),
         {:ok, _fetched} <- remote_git(main_copy, ["remote", "update", remote]),
         {:error, why} <- git(main_copy, ["merge", "--no-edit", "#{remote}/#{branch}"]),
         {:ok, _aborted} <- git(main_copy, ~w(merge --abort)) do
      conflicted("The main copy does not merge #{remote} #{branch}: #{why}")
    else
      _taken_or_none -> :ok
    end
  end

  # Seen live: a fix pushed to the remote for what stopped every new copy's
  # setup never reached a new copy, the main copy following its remote only at a
  # landing. A copy is cut from the main copy caught up; one that does not merge
  # is left as it is, for the next landing to report.
  defp catch_up(main_copy) do
    push = Workflow.Project.get(:push, %{})
    remote = push["remote"] || "origin"

    :global.trans({{__MODULE__, main_copy}, self()}, fn ->
      with {:ok, _url} <- git(main_copy, ["remote", "get-url", remote]),
           {:ok, _fetched} <- remote_git(main_copy, ["remote", "update", remote]),
           {:error, _why} <-
             git(main_copy, ["merge", "--no-edit", "#{remote}/#{push["branch"] || "dev"}"]),
           do: git(main_copy, ~w(merge --abort))
    end)
  end

  defp conflicted(why) do
    note = "#{why}\n\nNothing was landed or pushed. Hand in an issue with this conflict."

    if Workflow.Manager.configured(),
      do: Workflow.Project.task(fn -> Workflow.Messages.say("manager", "workflow", note) end)

    %{"status" => "conflicted", "note" => note}
  end

  defp land(main_copy, commit, remote, branch, before, id, trailers, kept) do
    message =
      if trailers == [],
        do: ["--no-edit"],
        else: ["-m", "Merge #{id}\n\n" <> Enum.join(trailers, "\n")]

    case merge(main_copy, commit, message, kept) do
      {:ok, _merged} ->
        {:ok, landed} = git(main_copy, ~w(rev-parse HEAD))

        # No such remote pushes nothing. A refused push never holds landing;
        # the next push carries everything. One that went is said on the channel.
        with {:ok, _url} <- git(main_copy, ["remote", "get-url", remote]),
             {:error, why} <- pushed(main_copy, remote, branch, landed, id) do
          note =
            "Landed, but the push to #{remote} #{branch} failed: #{why}\n\n" <>
              "Hand in an issue with this failure now; do not ask first."

          # Told once, in the background as the loop's landings are; nothing retries.
          if Workflow.Manager.configured(),
            do:
              Workflow.Project.task(fn -> Workflow.Messages.say("manager", "workflow", note) end)

          %{"status" => "promoted", "note" => note, "commit" => landed}
        else
          _pushed_or_no_remote -> %{"status" => "promoted", "commit" => landed}
        end

      {:stop, note} ->
        git(main_copy, ~w(merge --abort))
        %{"status" => "conflicted", "note" => note}

      {:error, why} ->
        git(main_copy, ~w(merge --abort))

        # The remote's new commits, just taken, are what the work conflicts with.
        if git(main_copy, ~w(rev-parse HEAD)) != {:ok, before} do
          # The work's own coder can settle this in its branch: sent back, not stopped.
          # Seen live: an approved journey stopped here, and every hand-in after it
          # stopped at the merge of main, so no agent could ever resolve it.
          %{
            "status" => "refused",
            "note" =>
              "It does not merge over #{remote} #{branch}'s new commits, which the main " <>
                "copy now has (#{String.slice(why, 0, 400)}). Merge the main copy's branch " <>
                "into yours, resolve it keeping what both sides mean, and commit."
          }
        else
          %{
            "status" => "refused",
            "note" =>
              "It does not merge into the main copy (#{String.slice(why, 0, 400)}). " <>
                "Merge the main copy's branch into yours, resolve it, and commit."
          }
        end
    end
  end

  @doc """
  Pushes the work's branch for its owner to look at before deciding, and says so
  to the server ("pushed"): it offers the decision once the work has a branch.
  Seen live: a design pass at approve had no branch, so its page had no buttons.
  """
  @spec offer(String.t(), String.t()) :: :ok
  def offer(root, id) do
    remote = Workflow.Project.get(:push, %{})["remote"] || "origin"

    with {:ok, branch} <- git(root, ~w(rev-parse --abbrev-ref HEAD)),
         {:ok, commit} <- git(root, ~w(rev-parse HEAD)),
         {:ok, _out} <-
           remote_git(root, ["push", "--force", remote, "HEAD:refs/heads/" <> branch]),
         do:
           Workflow.Server.push_all("pushed", %{
             "branch" => branch,
             "commit" => commit,
             "work" => id
           })

    :ok
  end

  # Seen live: a check printed a byte that is no text, the note could not be
  # written, and the work fell out of the loop.
  @doc false
  def note(output), do: output |> String.replace_invalid() |> String.slice(-4000, 4000)

  defp pushed(main_copy, remote, branch, commit, id) do
    with {:ok, _out} = ok <- remote_git(main_copy, ["push", remote, "HEAD:" <> branch]) do
      Workflow.Server.push_all("pushed", %{"branch" => branch, "commit" => commit, "work" => id})
      ok
    end
  end

  defp results(root, id) do
    with {:ok, json} <- File.read(path(root, id)),
         {:ok, %{} = kept} <- Jason.decode(json) do
      kept
    else
      _none -> %{}
    end
  end

  # One read, change and write of a work's results file at a time: two updates
  # close together each read it before the other wrote, and one was lost. The
  # lock is the file. Writes only a change; gives what was found.
  @doc "Changes what is kept for the work with `change`, one change at a time, and answers it."
  @spec update(String.t(), String.t(), (map() -> map())) :: map()
  def update(root, id, change) do
    path = path(root, id)

    :global.trans({{__MODULE__, :results, path}, self()}, fn ->
      found = results(root, id)
      kept = change.(found)

      if kept != found do
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, Jason.encode!(kept))
      end

      found
    end)
  end

  defp path(root, id) do
    {:ok, git_dir} = git(root, ~w(rev-parse --path-format=absolute --git-common-dir))
    Path.join([git_dir, "workflow", "#{id}.json"])
  end

  defp git(dir, args, opts \\ []) do
    case cmd("git", args, [cd: dir, stderr_to_stdout: true] ++ opts) do
      {out, 0} -> {:ok, String.trim(out)}
      {out, _status} -> {:error, String.trim(out)}
    end
  end

  @doc """
  The one place the loop runs a command (`just`, git) in a project: `run`
  (`System.cmd/3`, or what a test puts in its place), with the release's own
  variables (RELEASE_*, ERL_*, MIX_ENV, ROOTDIR, BINDIR, EMU, PROGNAME) taken out
  of the child's environment, so the project's commands use its own runtime.
  Every other variable passes through, and any `:env` the caller gives still applies.
  """
  @spec cmd(String.t(), [String.t()], keyword(), function()) ::
          {Collectable.t(), non_neg_integer()}
  def cmd(command, args, opts, run \\ Application.get_env(:workflow, :cmd, &System.cmd/3)) do
    given = Keyword.get(opts, :env, [])
    set = MapSet.new(given, fn {name, _} -> to_string(name) end)

    unset =
      for {name, _} <- System.get_env(), release_var?(name), name not in set, do: {name, nil}

    opts = Keyword.put(opts, :env, unset ++ given)
    run.(command, args, opts)
  end

  @doc false
  def release_var?(name),
    # Not all of MIX_*: a person's MIX_HOME says where their own mix keeps hex.
    do:
      name in ~w(ROOTDIR BINDIR EMU PROGNAME MIX_ENV) or
        String.starts_with?(name, ["RELEASE_", "ERL_"])
end
