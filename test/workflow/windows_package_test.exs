defmodule Workflow.WindowsPackageTest do
  use ExUnit.Case, async: true

  defp read(path), do: File.read!(Path.join(File.cwd!(), path))

  test "the release is built with the launchers of the system that builds it" do
    assert Workflow.MixProject.launchers_for({:win32, :nt}) == :windows
    assert Workflow.MixProject.launchers_for({:unix, :darwin}) == :unix
  end

  test "workflow.cmd gives Windows every command rel/env.sh.eex gives Unix" do
    cmd = read("packaging/windows/workflow.cmd")
    sh = read("rel/env.sh.eex")

    for [_, command] <- Regex.scan(~r/"\$1" = "([a-z-]+)"/, sh) do
      assert cmd =~ ~s(if "%~1" == "#{command}" goto), "workflow.cmd has no #{command}"
    end

    for main <-
          ~w(Workflow.SignIn.main Workflow.Init.main Workflow.Projects.main Workflow.Projects.print) do
      assert sh =~ main
      assert cmd =~ main
    end
  end

  test "init names the scheduled task on Windows, brew elsewhere" do
    assert Workflow.Init.start_step({:win32, :nt}) =~ "Start-ScheduledTask CodeMySpec"
    assert Workflow.Init.start_step({:unix, :darwin}) == "brew services start codemyspec"
  end

  test "the build packs what the installer checks for, and the READMEs name the install" do
    build = read("packaging/windows/build.ps1")
    install = read("packaging/windows/install.ps1")
    zip = "codemyspec-windows-x64.zip"
    assert build =~ zip and install =~ zip

    for packed <- ["cli\\workflow.cmd", "cli\\service.ps1"] do
      assert build =~ packed
      assert install =~ packed
    end

    assert read("packaging/README.md") =~ "packaging\\windows\\build.ps1"
    assert read("README.md") =~ "releases/latest/download/install.ps1"
  end

  test "the install is one person's: a task at sign-in, no service, no elevation" do
    install = read("packaging/windows/install.ps1")
    assert install =~ "Register-ScheduledTask" and install =~ "Start-ScheduledTask"
    assert install =~ "-AtLogOn" and install =~ "-RunLevel Limited"
    assert install =~ "Unregister-ScheduledTask"
    refute install =~ ~r/New-Service|RunAs|Get-Credential|shawl/i
  end

  test "the loop the task starts stops with the task, and its output is a log the README names" do
    service = read("packaging/windows/service.ps1")

    # The flag Workflow.Application starts Workflow.StopWithInput on, over a pipe only the script holds.
    assert service =~ "WORKFLOW_STOP_WITH_INPUT" and service =~ "RedirectStandardInput = $true"
    assert read("lib/workflow/application.ex") =~ ~s|System.get_env("WORKFLOW_STOP_WITH_INPUT")|
    assert service =~ "workflow.log"
    assert read("README.md") =~ "logs\\workflow.log"
  end
end
