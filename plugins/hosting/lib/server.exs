# The server tools: tools/server/hetzner/{probe,apply} call
# `Devops.Server.run/2`, which calls Hetzner Cloud's API itself. There is no
# CodeMySpec server half, and nothing in the app calls Hetzner.
#
# HETZNER_API_TOKEN comes from envs/<environment>.enc.env through sops: in our
# actions the job has already decrypted that file into its environment, so the
# variable is read from there; when it is not set, the file (from the current
# directory) is decrypted here with `sops -d`. The token goes into the
# Authorization header and nowhere else: every line written, and the CTRF
# result, is scrubbed of it. HETZNER_API_URL overrides the API's base URL (the
# tests point it at a local stub).
#
# Settings: name=<server> type=<server type> location=<location> are the spec;
# ipv4=<address> is too when given. apply also takes image=<image> (default
# ubuntu-24.04) and ssh_keys=<name,name> for a box it creates, and gives it the
# primary IP `ipv4` names. apply only creates: it never deletes or resizes, and
# a box that differs from the spec is reported and left alone.
#
# One event per line: `start`, `changed` when apply creates the box, `server`
# for the box, `result` naming the CTRF file, then `pass` or `fail`. Exit 0
# pass, 1 fail, 2 usage. The CTRF result goes to CTRF_RESULT when it is set,
# else to .code_my_spec/evidence/<reportId>.ctrf.json under the current
# directory.

Code.require_file("server_call.exs", __DIR__)

defmodule Devops.Server do
  @moduledoc false

  @api "https://api.hetzner.cloud/v1"
  @token "HETZNER_API_TOKEN"
  @image "ubuntu-24.04"

  def run(action, argv) do
    tool = "server/hetzner/#{action}"
    start = now()
    Process.put(:ctrf, %{tool: tool, start: start, tests: []})

    with {:ok, environment, settings} <- Devops.ServerCall.args(argv),
         {:ok, want} <- want(settings) do
      base = %{"tool" => tool, "environment" => environment, "name" => want.name}
      emit("start", base)

      case token(environment) do
        {:ok, token} ->
          act(action, token, want, base)

        {:error, text} ->
          check("#{@token} is set", {:error, text})
          finish(:fail, Map.put(base, "message", text))
      end
    else
      _ ->
        text =
          "usage: #{action} <environment> name=<server> type=<server type> location=<location> [ipv4=<address>]" <>
            if(action == :apply, do: " [image=<image>] [ssh_keys=<name,name>]", else: "")

        check("usage", {:error, text})
        finish(:usage, %{"tool" => tool, "message" => text})
    end
  end

  defp want(%{"name" => name, "type" => type, "location" => location} = settings)
       when name != "" and type != "" and location != "" do
    {:ok,
     %{
       name: name,
       type: type,
       location: location,
       ipv4: blank(Map.get(settings, "ipv4")),
       image: blank(Map.get(settings, "image")) || @image,
       ssh_keys: keys(Map.get(settings, "ssh_keys"))
     }}
  end

  defp want(_settings), do: :usage

  defp blank(value) when value in [nil, ""], do: nil
  defp blank(value), do: value

  defp keys(value) when value in [nil, ""], do: []
  defp keys(value), do: value |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

  # The token: HETZNER_API_TOKEN as the job decrypted it from the sops file,
  # else read from envs/<environment>.enc.env with sops here.
  defp token(environment) do
    case System.get_env(@token) do
      token when token not in [nil, ""] -> {:ok, remember(token)}
      _ -> from_sops(environment)
    end
  end

  defp from_sops(environment) do
    file = Path.join("envs", "#{environment}.enc.env")

    cond do
      not File.regular?(file) ->
        {:error, "#{@token} is not set and there is no #{file} to read it from with sops"}

      is_nil(System.find_executable("sops")) ->
        {:error, "#{@token} is not set and sops is not installed to read it from #{file}"}

      true ->
        case System.cmd("sops", ["-d", "--input-type", "dotenv", "--output-type", "json", file]) do
          {json, 0} ->
            case JSON.decode(json) do
              {:ok, %{@token => token}} when is_binary(token) and token != "" ->
                {:ok, remember(token)}

              {:ok, %{}} ->
                {:error, "#{file} holds no #{@token}"}

              _ ->
                {:error, "sops did not decrypt #{file} to a set of values"}
            end

          {_out, code} ->
            {:error, "sops could not decrypt #{file} (exit #{code})"}
        end
    end
  end

  defp remember(token) do
    Process.put(:hetzner_token, token)
    token
  end

  defp act(action, token, want, base) do
    with {:ok, found} <- server(token, want.name),
         {:ok, box} <- converge(action, token, want, found, base) do
      case box do
        nil ->
          check("#{want.name} exists", {:error, "Hetzner has no server named #{want.name}"})

          finish(
            :fail,
            Map.put(
              base,
              "message",
              "#{want.name} is missing: Hetzner has no server by that name"
            )
          )

        box ->
          check("#{want.name} exists", :ok)
          seen = view(box)
          emit("server", Map.merge(base, seen))

          wrong =
            for {key, label} <- [{:type, "type"}, {:location, "location"}, {:ipv4, "ipv4"}],
                Map.fetch!(want, key) != nil,
                Map.fetch!(want, key) != seen[label] do
              check(
                "#{want.name} #{label}",
                {:error, "#{label} is #{seen[label]}, the spec says #{Map.fetch!(want, key)}"}
              )

              "#{label} is #{seen[label]}, the spec says #{Map.fetch!(want, key)}"
            end

          for {key, label} <- [{:type, "type"}, {:location, "location"}, {:ipv4, "ipv4"}],
              Map.fetch!(want, key) != nil,
              Map.fetch!(want, key) == seen[label],
              do: check("#{want.name} #{label}", :ok)

          facts = Map.take(seen, ~w(name type location ipv4))

          case wrong do
            [] ->
              finish(
                :pass,
                base
                |> Map.put(
                  "message",
                  "#{want.name} is #{seen["type"]} in #{seen["location"]} at #{seen["ipv4"]}"
                )
                |> Map.put("facts", facts)
              )

            wrong ->
              stop =
                if action == :apply,
                  do: "; apply never deletes or resizes a box, so it changed nothing",
                  else: ""

              finish(
                :fail,
                base
                |> Map.put(
                  "message",
                  "#{want.name} does not match its spec: #{Enum.join(wrong, "; ")}#{stop}"
                )
                |> Map.put("facts", facts)
              )
          end
      end
    else
      {:error, text} ->
        check("Hetzner answers", {:error, text})
        finish(:fail, Map.put(base, "message", text))
    end
  end

  defp server(token, name) do
    case call(token, :get, "/servers?name=" <> URI.encode_www_form(name)) do
      {:ok, %{"servers" => servers}} when is_list(servers) ->
        {:ok, Enum.find(servers, &(&1["name"] == name))}

      {:ok, _} ->
        {:error, "Hetzner would not list the servers: no list in the answer"}

      {:error, text} ->
        {:error, "Hetzner would not list the servers: #{text}"}
    end
  end

  # probe reads only; apply creates a missing box and touches nothing else.
  defp converge(:probe, _token, _want, found, _base), do: {:ok, found}
  defp converge(:apply, _token, _want, %{} = found, _base), do: {:ok, found}

  defp converge(:apply, token, want, nil, base) do
    with {:ok, public_net} <- public_net(token, want) do
      body =
        %{
          "name" => want.name,
          "server_type" => want.type,
          "location" => want.location,
          "image" => want.image,
          "start_after_create" => true
        }
        |> then(&if(want.ssh_keys == [], do: &1, else: Map.put(&1, "ssh_keys", want.ssh_keys)))
        |> then(&if(public_net, do: Map.put(&1, "public_net", public_net), else: &1))

      case call(token, :post, "/servers", body) do
        {:ok, %{"server" => %{} = box}} ->
          emit("changed", base |> Map.merge(view(box)) |> Map.put("action", "created"))
          {:ok, box}

        {:ok, _} ->
          {:error, "Hetzner did not say what it created"}

        {:error, text} ->
          {:error, "Hetzner would not create #{want.name}: #{text}"}
      end
    end
  end

  # A box created with an ipv4 in its spec takes the primary IP holding it.
  defp public_net(_token, %{ipv4: nil}), do: {:ok, nil}

  defp public_net(token, %{ipv4: ip}) do
    case call(token, :get, "/primary_ips?ip=" <> URI.encode_www_form(ip)) do
      {:ok, %{"primary_ips" => ips}} when is_list(ips) ->
        case Enum.find(ips, &(&1["ip"] == ip)) do
          %{"id" => id} -> {:ok, %{"enable_ipv4" => true, "ipv4" => id}}
          nil -> {:error, "Hetzner has no primary IP #{ip} to give a new box"}
        end

      {:ok, _} ->
        {:error, "Hetzner would not list the primary IPs: no list in the answer"}

      {:error, text} ->
        {:error, "Hetzner would not list the primary IPs: #{text}"}
    end
  end

  defp view(box) do
    %{
      "id" => box["id"],
      "name" => box["name"],
      "status" => box["status"],
      "type" => get_in(box, ["server_type", "name"]),
      "location" => get_in(box, ["datacenter", "location", "name"]),
      "ipv4" => get_in(box, ["public_net", "ipv4", "ip"])
    }
  end

  defp call(token, method, path, body \\ nil) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    base = System.get_env("HETZNER_API_URL") || @api
    url = String.to_charlist(String.trim_trailing(base, "/") <> path)

    headers = [
      {~c"authorization", String.to_charlist("Bearer " <> token)},
      {~c"accept", ~c"application/json"}
    ]

    request =
      if body,
        do: {url, headers, ~c"application/json", JSON.encode!(body)},
        else: {url, headers}

    case :httpc.request(method, request, http_options(base), body_format: :binary) do
      {:ok, {{_, status, _}, _headers, reply}} ->
        case JSON.decode(reply) do
          {:ok, %{} = answer} when status in 200..299 ->
            {:ok, answer}

          {:ok, %{"error" => %{"message" => message} = error}} ->
            {:error, "HTTP #{status}: #{message} (#{error["code"]})"}

          _ ->
            {:error, "HTTP #{status}: #{reply}"}
        end

      {:error, reason} ->
        {:error, "request to #{base} failed: #{inspect(reason)}"}
    end
  end

  defp http_options("https" <> _),
    do: [timeout: 60_000, ssl: :httpc.ssl_verify_host_options(true)]

  defp http_options(_base), do: [timeout: 60_000]

  # One CTRF test per thing checked: the box exists, then each of its spec.
  defp check(name, outcome) do
    ctrf = Process.get(:ctrf)
    stop = now()
    last = Enum.reduce(ctrf.tests, ctrf.start, &max(&1["stop"], &2))

    test =
      case outcome do
        :ok -> %{"name" => name, "status" => "passed"}
        {:error, text} -> %{"name" => name, "status" => "failed", "message" => text}
      end

    test = Map.merge(test, %{"duration" => stop - last, "start" => last, "stop" => stop})
    Process.put(:ctrf, %{ctrf | tests: ctrf.tests ++ [test]})
  end

  defp write_ctrf(event) do
    ctrf = Process.get(:ctrf)
    stop = now()
    tests = ctrf.tests
    count = fn status -> Enum.count(tests, &(&1["status"] == status)) end
    id = uuid()

    report = %{
      "reportFormat" => "CTRF",
      "specVersion" => "0.3.0",
      "reportId" => id,
      "timestamp" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "generatedBy" => ctrf.tool,
      "results" => %{
        "tool" => %{"name" => ctrf.tool},
        "summary" => %{
          "tests" => length(tests),
          "passed" => count.("passed"),
          "failed" => count.("failed"),
          "skipped" => 0,
          "pending" => 0,
          "other" => 0,
          "start" => ctrf.start,
          "stop" => stop
        },
        "tests" => tests,
        "extra" => %{"outcome" => event}
      }
    }

    path =
      case System.get_env("CTRF_RESULT") do
        path when path not in [nil, ""] -> path
        _ -> Path.join([".code_my_spec", "evidence", "#{id}.ctrf.json"])
      end

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(path, report |> JSON.encode!() |> scrub()) do
      {:ok, path}
    end
  end

  defp now, do: System.system_time(:millisecond)

  defp uuid do
    <<a::32, b::16, _::4, c::12, _::2, d::62>> = :crypto.strong_rand_bytes(16)

    <<a::32, b::16, 4::4, c::12, 2::2, d::62>>
    |> Base.encode16(case: :lower)
    |> then(fn hex ->
      <<p1::binary-8, p2::binary-4, p3::binary-4, p4::binary-4, p5::binary-12>> = hex
      Enum.join([p1, p2, p3, p4, p5], "-")
    end)
  end

  @doc "Writes one event as one JSON line on stdout, scrubbed of the Hetzner token."
  def emit(event, fields) do
    fields
    |> Map.put("event", event)
    |> JSON.encode!()
    |> scrub()
    |> IO.puts()
  end

  defp scrub(text) do
    [System.get_env(@token), Process.get(:hetzner_token)]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.reduce(text, &String.replace(&2, &1, "[redacted]"))
  end

  defp finish(:pass, fields), do: halt("pass", fields, 0)
  defp finish(:fail, fields), do: halt("fail", fields, 1)
  defp finish(:usage, fields), do: halt("fail", fields, 2)

  defp halt(event, fields, code) do
    case write_ctrf(event) do
      {:ok, path} ->
        emit("result", %{"tool" => fields["tool"], "ctrf" => path})

      {:error, reason} ->
        emit("result", %{
          "tool" => fields["tool"],
          "message" => "could not write the CTRF result: #{inspect(reason)}"
        })
    end

    emit(event, fields)
    System.halt(code)
  end
end
