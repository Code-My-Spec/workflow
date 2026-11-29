defmodule Workflow.LoopNoticeTrimmedTest do
  use ExUnit.Case, async: true

  alias Workflow.Messages

  test "a short notice is passed on whole" do
    assert Messages.trimmed("issue a: done") == "issue a: done"
  end

  test "a long one keeps what stopped and why, and says how much was cut" do
    text =
      "issue a: stopped at copy-setup: " <>
        String.duplicate("x", 100_000) <> " exit 1. Hand in an issue."

    trimmed = Messages.trimmed(text)

    assert String.length(trimmed) < 4_100
    assert trimmed =~ ~r/^issue a: stopped at copy-setup: /
    assert String.ends_with?(trimmed, "exit 1. Hand in an issue.")
    assert trimmed =~ ~r/\[\d+ characters cut\]/
  end
end
