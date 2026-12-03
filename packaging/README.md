# Packaging the loop for Homebrew

The loop is released as a plain `mix release` tarball (bundled ERTS, no Elixir
or Erlang needed), installed by the formula `packaging/codemyspec.rb` as
the `workflow` command.

## Build (Apple silicon Mac, with Elixir and just installed)

Check out the commit tagged `v<version>`, then, in the repository's root, run,
giving the version and the CodeMySpec app's repository:

    just release <version> <app>

It refuses unless the version is N.N.N and HEAD is tagged `v<version>` (it
never tags). It runs `just package <app>`, which copies the app's
`plugins/phoenix` and interview skill into the release and builds
`_build/codemyspec-darwin-arm64.tar.gz` (the tarball is public: it stops on
personal paths, emails and keys). It uploads the tarball as GitHub release
`v<version>`, fills `packaging/codemyspec.rb`'s `url` and `sha256`
in, and pushes that formula to Code-My-Spec/homebrew-tap.

The tarball is built for the architecture and macOS of the machine that builds it.

## Build by hand (publishes nothing)

In the repository's root, giving the CodeMySpec app's repository, run:

    just package <app>

It prints two lines, `tarball: <path>` and `sha256: <hash>`. Copy
`packaging/codemyspec.rb` and, in the copy, replace `__URL__` with the url the
tarball will be downloaded from (`.../releases/download/v<version>/...`, which
is where Homebrew reads the version from) and `__SHA256__` with the printed
hash. Those two are the only lines to edit. Then
hand off the tarball and the filled-in formula to the owner, who uploads the
tarball and puts the formula in the tap.

## Install and run

    brew install codemyspec           # from the tap that holds the formula
    workflow sign-in                  # once ~/.workflow/config.json names the server

Install Claude Code (the `claude` command) yourself, since brew does not provide
it, and run `claude` once to sign in:

    curl -fsSL https://claude.ai/install.sh | bash

The formula brings `git` and `just`. `~/.workflow/config.json`, for example:

      {
        "manager": {"agent": {"provider": "claude-code"}, "repo": "/path/to/your/repo", "cap": 3},
        "server": {"url": "wss://YOUR-SERVER/socket/websocket", "project_id": "YOUR-PROJECT-ID"}
      }

Run it as a service:

    brew services start codemyspec
    brew services stop codemyspec

Each further project is added from its repository, with no restart
(`workflow add --server ... --project ...`; see "More than one project" in the README).

It listens on 127.0.0.1:4010 (`WORKFLOW_PORT` overrides). Logs: `$(brew --prefix)/var/log/codemyspec.log`.
To run it by hand without the service: `WORKFLOW_PORT=4099 workflow start`.

## Windows (x64)

There is no Homebrew on Windows: the package is a zip of the same plain
`mix release`, built on Windows, and `packaging/windows/install.ps1` installs it
for one person, with no Administrator rights, as `brew services` does on a Mac.

Build it on an x64 Windows machine with Elixir, Erlang and git, in the
repository's root, giving the CodeMySpec app's repository:

    powershell -ExecutionPolicy Bypass -File packaging\windows\build.ps1 -App <app>

It prints `zip: <path>` and `sha256: <hash>` for
`_build\codemyspec-windows-x64.zip`, and publishes nothing. The zip holds the
release (`bin\workflow.bat`, its own Erlang), `cli\workflow.cmd` (the
`workflow` command: `sign-in`, `init`, `add` and `projects`, as
`rel/env.sh.eex` gives them on Unix), `cli\service.ps1` (what the scheduled
task runs) and the app's plugin and instructions. Upload the zip and
`packaging/windows/install.ps1` to the GitHub release `v<version>`: the install
line in the README downloads both from the latest release.

`install.ps1` unpacks the zip into `%LOCALAPPDATA%\CodeMySpec\app`, adds its
`cli` folder to the person's PATH, and registers and starts the scheduled task
`CodeMySpec`: `cli\service.ps1`, as that person, at each sign-in, with no
window. `service.ps1` starts the loop, starts it again if it stops, and writes
what it prints to `%LOCALAPPDATA%\CodeMySpec\logs\workflow.log` (turned over
at 5 MB, three kept).

Nothing is left running when the task ends. The loop's standard input is a pipe
that only `service.ps1` holds, and the loop stops when it closes
(`WORKFLOW_STOP_WITH_INPUT`, `Workflow.StopWithInput`). An upgrade or `-Uninstall` ends the
task, waits for every process running from the install's folder to go, and ends
by its id any still there after 20 seconds.

The release runs without Erlang's own network on Windows (`rel/env.bat.eex`),
so Windows Firewall asks nothing; `bin\workflow.bat stop` and `remote` do not
work there.

A second install beside the first, to try a build:

    install.ps1 -Zip <zip> -TaskName WorkflowTrial -InstallDir C:\WorkflowTrial -Port 4020 -DataDir C:\WorkflowTrialData
    install.ps1 -TaskName WorkflowTrial -InstallDir C:\WorkflowTrial -Uninstall
