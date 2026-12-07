# The DNS tools: tools/dns/cloudflare/{probe,apply} call `Devops.Dns.run/2`,
# which calls Cloudflare's API itself. There is no CodeMySpec server half.
#
# Reads CLOUDFLARE_API_TOKEN from the environment (in our actions it comes from
# the environment's sops file) and fails naming it when it is not set. The token goes into the
# Authorization header and nowhere else: every line written is scrubbed of it.
# CLOUDFLARE_API_URL overrides the API's base URL (the tests point it at
# recorded Cloudflare responses).
#
# Settings: zone=<zone> and address=<ip> are required; host=<name> defaults to
# <environment>.<zone>, ttl=<seconds> to 60. The record wanted is one A record,
# host -> address, unproxied. One event per line: `start`, a `changed` per
# write (apply only), a `record` per record at the host, then `pass` or `fail`.

Code.require_file("server_call.exs", __DIR__)

defmodule Devops.Dns do
  @moduledoc false

  @api "https://api.cloudflare.com/client/v4"
  @token "CLOUDFLARE_API_TOKEN"
  # The types that cannot sit beside an A record at the same name.
  @conflicting ~w(A AAAA CNAME)

  def run(action, argv) do
    tool = "dns/cloudflare/#{action}"

    with {:ok, environment, settings} <- Devops.ServerCall.args(argv),
         {:ok, want} <- want(environment, settings) do
      base = %{"tool" => tool, "environment" => environment}
      emit("start", Map.put(base, "host", want.host))

      case System.get_env(@token) do
        token when token in [nil, ""] ->
          finish(
            :fail,
            Map.put(
              base,
              "message",
              "#{@token} is not set: it is the Cloudflare API token these tools call Cloudflare with"
            )
          )

        token ->
          act(action, token, want, base)
      end
    else
      _ ->
        finish(:usage, %{
          "tool" => tool,
          "message" =>
            "usage: #{action} <environment> zone=<zone> address=<ip> [host=<name>] [ttl=<seconds>]"
        })
    end
  end

  defp want(environment, %{"zone" => zone, "address" => address} = settings)
       when zone != "" and address != "" do
    {:ok,
     %{
       zone: zone,
       address: address,
       host: Map.get(settings, "host", "#{environment}.#{zone}"),
       ttl: Map.get(settings, "ttl", 60)
     }}
  end

  defp want(_environment, _settings), do: :usage

  defp act(action, token, want, base) do
    with {:ok, zone} <- zone_id(token, want.zone),
         {:ok, records} <- records(token, zone, want.host),
         {:ok, records} <- converge(action, token, zone, want, records, base) do
      for record <- records, do: emit("record", Map.merge(base, view(record)))

      if right?(records, want) do
        finish(
          :pass,
          base
          |> Map.put("message", "#{want.host} is A #{want.address}, unproxied")
          |> Map.put("facts", %{"host" => want.host, "address" => want.address})
        )
      else
        finish(:fail, Map.put(base, "message", wrong(records, want)))
      end
    else
      {:error, text} -> finish(:fail, Map.put(base, "message", text))
    end
  end

  defp zone_id(token, zone) do
    case call(token, :get, "/zones?name=" <> URI.encode_www_form(zone)) do
      {:ok, zones} when is_list(zones) ->
        case Enum.find(zones, &(&1["name"] == zone)) do
          %{"id" => id} -> {:ok, id}
          nil -> {:error, "Cloudflare has no zone #{zone} this token can see"}
        end

      {:ok, _} ->
        {:error, "Cloudflare would not list the zones: no list in the answer"}

      {:error, text} ->
        {:error, "Cloudflare would not list the zones: #{text}"}
    end
  end

  defp records(token, zone, host) do
    case call(token, :get, "/zones/#{zone}/dns_records?name=" <> URI.encode_www_form(host)) do
      {:ok, records} when is_list(records) ->
        {:ok, Enum.filter(records, &(&1["name"] == host and &1["type"] in @conflicting))}

      {:ok, _} ->
        {:error, "Cloudflare would not list the records for #{host}: no list in the answer"}

      {:error, text} ->
        {:error, "Cloudflare would not list the records for #{host}: #{text}"}
    end
  end

  defp converge(:probe, _token, _zone, _want, records, _base), do: {:ok, records}

  # Keeps the first A record at the host (made right), deletes every other
  # record that conflicts with it, and creates one when there is none. A host
  # that is already right gets no write at all, so a second apply changes
  # nothing.
  defp converge(:apply, token, zone, want, records, base) do
    {keep, extra} =
      case Enum.split_with(records, &(&1["type"] == "A")) do
        {[first | rest], others} -> {first, rest ++ others}
        {[], others} -> {nil, others}
      end

    with :ok <- delete(token, zone, extra, base),
         {:ok, record} <- put(token, zone, keep, want, base) do
      {:ok, [record]}
    end
  end

  defp delete(_token, _zone, [], _base), do: :ok

  defp delete(token, zone, [record | rest], base) do
    case call(token, :delete, "/zones/#{zone}/dns_records/#{record["id"]}") do
      {:ok, _} ->
        emit("changed", base |> Map.merge(view(record)) |> Map.put("action", "deleted"))
        delete(token, zone, rest, base)

      {:error, text} ->
        {:error, "Cloudflare would not delete #{record["type"]} #{record["name"]}: #{text}"}
    end
  end

  defp put(token, zone, nil, want, base) do
    body = %{
      "type" => "A",
      "name" => want.host,
      "content" => want.address,
      "ttl" => want.ttl,
      "proxied" => false
    }

    write(token, :post, "/zones/#{zone}/dns_records", body, "created", base)
  end

  defp put(token, zone, record, want, base) do
    if right?([record], want) do
      {:ok, record}
    else
      body = %{"content" => want.address, "ttl" => want.ttl, "proxied" => false}
      write(token, :patch, "/zones/#{zone}/dns_records/#{record["id"]}", body, "updated", base)
    end
  end

  defp write(token, method, path, body, action, base) do
    case call(token, method, path, body) do
      {:ok, %{} = record} ->
        emit("changed", base |> Map.merge(view(record)) |> Map.put("action", action))
        {:ok, record}

      {:ok, _} ->
        {:error, "Cloudflare did not say what it #{action}"}

      {:error, text} ->
        {:error, "Cloudflare would not write A #{body["name"] || path}: #{text}"}
    end
  end

  defp right?(records, want) do
    match?(
      [%{"type" => "A", "content" => content, "proxied" => false, "ttl" => ttl}]
      when content == want.address and ttl == want.ttl,
      records
    )
  end

  defp wrong(records, want) do
    says =
      case records do
        [] ->
          "no record"

        records ->
          Enum.map_join(
            records,
            ", ",
            &"#{&1["type"]} #{&1["content"]} proxied=#{&1["proxied"]} ttl=#{&1["ttl"]}"
          )
      end

    "#{want.host} should be A #{want.address}, unproxied, ttl=#{want.ttl}; Cloudflare says #{says}"
  end

  defp view(record), do: Map.take(record, ~w(id name type content proxied ttl))

  defp call(token, method, path, body \\ nil) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    base = System.get_env("CLOUDFLARE_API_URL") || @api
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
          {:ok, %{"result" => result}} when status in 200..299 ->
            {:ok, result}

          {:ok, %{"errors" => [_ | _] = errors}} ->
            {:error, "HTTP #{status}: " <> Enum.map_join(errors, "; ", &error_text/1)}

          _ ->
            {:error, "HTTP #{status}: #{reply}"}
        end

      {:error, reason} ->
        {:error, "request to #{base} failed: #{inspect(reason)}"}
    end
  end

  defp error_text(%{"message" => message} = error), do: "#{message} (#{error["code"]})"
  defp error_text(error), do: JSON.encode!(error)

  defp http_options("https" <> _),
    do: [timeout: 60_000, ssl: :httpc.ssl_verify_host_options(true)]

  defp http_options(_base), do: [timeout: 60_000]

  @doc "Writes one event as one JSON line on stdout, scrubbed of the Cloudflare token."
  def emit(event, fields) do
    fields
    |> Map.put("event", event)
    |> JSON.encode!()
    |> scrub()
    |> IO.puts()
  end

  defp scrub(text) do
    case System.get_env(@token) do
      token when token in [nil, ""] -> text
      token -> String.replace(text, token, "[redacted]")
    end
  end

  defp finish(:pass, fields), do: halt("pass", fields, 0)
  defp finish(:fail, fields), do: halt("fail", fields, 1)
  defp finish(:usage, fields), do: halt("fail", fields, 2)

  defp halt(event, fields, code) do
    emit(event, fields)
    System.halt(code)
  end
end
