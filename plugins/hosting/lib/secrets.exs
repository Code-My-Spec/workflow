# Shared by tools/secrets/sops/list and set: an environment's secrets are the
# sops file envs/<env>.enc.env in the current directory (the app's repo). sops
# decrypts it with the age key in SOPS_AGE_KEY, which in our actions is the
# environment's SOPS_AGE_KEY GitHub environment secret.
#
# No secret value is ever printed: the decrypted file is reduced to its keys
# before anything is written, and set reads the value from a file.

Code.require_file("server_call.exs", __DIR__)

defmodule Devops.Secrets do
  @moduledoc false

  alias Devops.ServerCall

  def run(:list, argv) do
    tool = "secrets/list"

    case ServerCall.args(argv) do
      {:ok, environment, %{"words" => []} = settings} when map_size(settings) == 1 ->
        ServerCall.emit("start", %{"tool" => tool, "environment" => environment})
        file = file(environment)

        case keys(file) do
          {:ok, keys} ->
            ServerCall.finish(:pass, %{
              "tool" => tool,
              "environment" => environment,
              "message" => "#{file} holds #{length(keys)} keys",
              "facts" => %{"file" => file, "keys" => keys}
            })

          {:error, text} ->
            fail(tool, environment, text)
        end

      _ ->
        ServerCall.finish(:usage, %{"tool" => tool, "message" => "usage: list <environment>"})
    end
  end

  def run(:set, argv) do
    tool = "secrets/set"

    case ServerCall.args(argv) do
      {:ok, environment, %{"words" => [key, value_file]} = settings}
      when map_size(settings) == 1 ->
        ServerCall.emit("start", %{"tool" => tool, "environment" => environment, "key" => key})
        file = file(environment)

        with :ok <- valid_key(key),
             {:ok, value} <- value(value_file),
             :ok <- exists(file),
             :ok <- set(file, key, value) do
          ServerCall.finish(:pass, %{
            "tool" => tool,
            "environment" => environment,
            "message" => "set #{key} in #{file}",
            "facts" => %{"file" => file, "key" => key}
          })
        else
          {:error, text} -> fail(tool, environment, text)
        end

      _ ->
        ServerCall.finish(:usage, %{
          "tool" => tool,
          "message" => "usage: set <environment> <KEY> <file>"
        })
    end
  end

  defp fail(tool, environment, text),
    do:
      ServerCall.finish(:fail, %{"tool" => tool, "environment" => environment, "message" => text})

  defp file(environment), do: Path.join("envs", "#{environment}.enc.env")

  defp exists(file) do
    if File.regular?(file), do: :ok, else: {:error, "no file named #{file}"}
  end

  defp valid_key(key) do
    if key =~ ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/,
      do: :ok,
      else: {:error, "#{inspect(key)} is not a secret key name"}
  end

  defp value(value_file) do
    case File.read(value_file) do
      {:ok, value} -> {:ok, String.trim_trailing(value, "\n")}
      {:error, _} -> {:error, "no file named #{value_file}"}
    end
  end

  # The decrypted file's keys, never its values. sops's own error text is
  # passed on, since it names no value.
  defp keys(file) do
    with :ok <- exists(file) do
      case sops(["-d", "--input-type", "dotenv", "--output-type", "dotenv", file]) do
        {:ok, plain} ->
          keys =
            plain
            |> String.split(~r/\r?\n/)
            |> Enum.reject(&(String.trim(&1) == "" or String.starts_with?(String.trim(&1), "#")))
            |> Enum.flat_map(fn line ->
              case String.split(line, "=", parts: 2) do
                [key, _value] -> [String.trim(key)]
                _ -> []
              end
            end)

          {:ok, keys}

        {:error, status, err} ->
          {:error, "sops -d #{file} exited #{status}: #{String.trim(err)}"}
      end
    end
  end

  defp set(file, key, value) do
    args = [
      "--input-type",
      "dotenv",
      "--output-type",
      "dotenv",
      "--set",
      ~s(["#{key}"] ) <> JSON.encode!(value),
      file
    ]

    case sops(args) do
      {:ok, _out} -> :ok
      {:error, status, err} -> {:error, "sops --set #{key} exited #{status}: #{String.trim(err)}"}
    end
  end

  # stderr is kept apart from stdout, so a decrypted value never reaches an
  # error message.
  defp sops(args) do
    case System.find_executable("sops") do
      nil ->
        {:error, 127, "no sops on PATH"}

      sops ->
        err = Path.join(System.tmp_dir!(), "sops-#{System.unique_integer([:positive])}.err")

        try do
          {out, status} = System.cmd("sh", ["-c", ~s(exec "$0" "$@" 2>"#{err}"), sops | args])
          stderr = File.read(err) |> elem(1) |> to_string()
          if status == 0, do: {:ok, out}, else: {:error, status, stderr}
        after
          File.rm(err)
        end
    end
  end
end
