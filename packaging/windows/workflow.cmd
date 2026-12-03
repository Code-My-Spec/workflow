@echo off
rem The `workflow` command on Windows: install.ps1 puts this folder on PATH.
rem It is rel/env.sh.eex for Windows: `workflow sign-in` signs the loop in to
rem its server (Workflow.SignIn), `workflow init` writes its config.json
rem (Workflow.Init), `workflow add` adds a project to the installed service and
rem `workflow projects` lists them (Workflow.Projects). Every other command
rem (start, stop, pid, version, eval, rpc, remote) is the release's own.
rem
rem Each runs with the port and data folder the loop was installed with
rem (service.env, written by install.ps1), so the command and the loop agree.
setlocal
set "WORKFLOW_BAT=%~dp0..\bin\workflow.bat"
if exist "%~dp0..\service.env" for /f "usebackq eol=# tokens=1,* delims==" %%K in ("%~dp0..\service.env") do if not defined %%K set "%%K=%%L"

if "%~1" == "sign-in" goto sign_in
if "%~1" == "init" goto init
if "%~1" == "add" goto add
if "%~1" == "projects" goto projects

call "%WORKFLOW_BAT%" %*
exit /b %ERRORLEVEL%

:sign_in
call "%WORKFLOW_BAT%" eval "Workflow.SignIn.main()"
exit /b %ERRORLEVEL%

rem The arguments reach the release after the expression, the command's own name first.
:init
call "%WORKFLOW_BAT%" eval "Workflow.Init.main(tl(System.argv()))" %*
exit /b %ERRORLEVEL%

:add
call "%WORKFLOW_BAT%" eval "Workflow.Projects.main(tl(System.argv()))" %*
exit /b %ERRORLEVEL%

:projects
call "%WORKFLOW_BAT%" eval "Workflow.Projects.print()"
exit /b %ERRORLEVEL%
