defmodule Workflow.AChangedCapNeedsNoRestartTest do
  # Not async: the works directory is the whole application's.
  use ExUnit.Case

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    was = for key <- [:works_dir, :machine_dir], do: {key, Application.fetch_env(:workflow, key)}
    Application.put_env(:workflow, :works_dir, Path.join([dir, "home", "works"]))
    Application.put_env(:workflow, :machine_dir, Path.join(dir, "machine"))
    File.mkdir_p!(Path.join([dir, "home", "works"]))

    on_exit(fn ->
      for {key, value} <- was do
        case value do
          {:ok, value} -> Application.put_env(:workflow, key, value)
          :error -> Application.delete_env(:workflow, key)
        end
      end
    end)

    %{config: Path.join([dir, "home", "config.json"])}
  end

  test "the cap is the one config.json names now, whatever cap the caller kept", %{config: config} do
    # No config.json: the caller's cap stands.
    assert {0, 3} = Workflow.Machine.in_flight(3)

    File.write!(config, Jason.encode!(%{"manager" => %{"cap" => 10}}))
    # A work that waited under 3 asks with 3, and does not pin the machine there.
    assert {0, 10} = Workflow.Machine.in_flight(3)

    File.write!(config, Jason.encode!(%{"manager" => %{"cap" => 4}}))
    assert {0, 4} = Workflow.Machine.in_flight(10)
  end
end
