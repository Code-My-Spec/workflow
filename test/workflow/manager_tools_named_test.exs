defmodule Workflow.ManagerToolsNamedTest do
  use ExUnit.Case, async: true

  @router Path.expand("../../lib/workflow/router.ex", __DIR__)
  @readme Path.expand("../../README.md", __DIR__)

  @manager_tools ~w(hand_in decide look tell stop message_chat send_message pause resume start_task tap_out)

  test "the router comment and the README name the manager tools on /mcp/manager" do
    assert File.read!(@router) =~
             "# The manager's tools (hand_in, decide, look, tell, stop, message_chat, send_message, pause, resume, start_task, tap_out)"

    [_, endpoint] = Regex.run(~r/^- `POST \/mcp\/manager`(.*?)^\S/ms, File.read!(@readme))
    for tool <- @manager_tools ++ ["say", "inbox"], do: assert(endpoint =~ "`#{tool}`", tool)
  end
end
