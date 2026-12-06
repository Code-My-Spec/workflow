# The email tools: tools/email/resend/{probe,apply} call `Devops.Email.run/2`,
# which calls Resend's API itself. There is no CodeMySpec server half.
#
# Reads RESEND_API_KEY from the environment (in our actions it comes from
# the environment's sops file) and fails naming it when it is not set. The key goes into the
# Authorization header and nowhere else: every line written is scrubbed of it.
# RESEND_API_URL overrides the API's base URL (the tests point it at recorded
# Resend responses).
#
# Settings: zone=<zone> or domain=<name>; the sending domain defaults to
# <environment>.<zone>. region=<region> defaults to us-east-1 and is used only
# when apply creates the domain. One event per line: `start`, a `changed` per
# write (apply only), a `record` per DNS record Resend asks for, then `pass` or
# `fail`.
#
# probe passes when the domain exists in Resend and is verified. apply creates
# the domain when Resend has none by that name, asks Resend to verify it when it
# is not verified yet, and passes when the domain exists; a domain that is
# already verified gets no write at all.

Code.require_file("server_call.exs", __DIR__)

defmodule Devops.Email do
  @moduledoc false

  @api "https://api.resend.com"
  @token "RESEND_API_KEY"
  @region "us-east-1"

  def run(action, argv) do
    tool = "email/resend/#{action}"

    with {:ok, environment, settings} <- Devops.ServerCall.args(argv),
         {:ok, want} <- want(environment, settings) do
      base = %{"tool" => tool, "environment" => environment}
      emit("start", Map.put(base, "domain", want.domain))

      case System.get_env(@token) do
        token when token in [nil, ""] ->
          finish(
            :fail,
            Map.put(
              base,
              "message",
              "#{@token} is not set: it is the Resend API key these tools call Resend with"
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
            "usage: #{action} <environment> zone=<zone> | domain=<name> [region=<region>]"
        })
    end
  end

  defp want(environment, settings) do
    domain =
      case settings do
        %{"domain" => domain} when domain != "" -> domain
        %{"zone" => zone} when zone != "" -> "#{environment}.#{zone}"
        _ -> nil
      end

    if domain,
      do: {:ok, %{domain: domain, region: Map.get(settings, "region", @region)}},
      else: :usage
  end

  defp act(action, token, want, base) do
    with {:ok, found} <- find(token, want.domain),
         {:ok, domain} <- converge(action, token, found, want, base) do
      for record <- domain["records"] || [], do: emit("record", Map.merge(base, view(record)))

      facts = %{"domain" => want.domain, "id" => domain["id"], "status" => domain["status"]}

      cond do
        domain["status"] == "verified" ->
          finish(
            :pass,
            base
            |> Map.put("message", "#{want.domain} is verified in Resend")
            |> Map.put("facts", facts)
          )

        action == :apply ->
          finish(
            :pass,
            base
            |> Map.put(
              "message",
              "#{want.domain} is in Resend, #{domain["status"]}: publish its records for it to verify"
            )
            |> Map.put("facts", facts)
          )

        true ->
          finish(
            :fail,
            Map.put(
              base,
              "message",
              "#{want.domain} is #{domain["status"]} in Resend, not verified"
            )
          )
      end
    else
      {:error, text} -> finish(:fail, Map.put(base, "message", text))
    end
  end

  # The domain by name, with its records (the list leaves them out), or nil.
  defp find(token, name) do
    case call(token, :get, "/domains") do
      {:ok, %{"data" => domains}} when is_list(domains) ->
        case Enum.find(domains, &(&1["name"] == name)) do
          nil -> {:ok, nil}
          %{"id" => id} -> domain(token, id, name)
        end

      {:ok, _} ->
        {:error, "Resend would not list the domains: no list in the answer"}

      {:error, text} ->
        {:error, "Resend would not list the domains: #{text}"}
    end
  end

  defp domain(token, id, name) do
    case call(token, :get, "/domains/#{id}") do
      {:ok, %{"id" => _} = domain} -> {:ok, domain}
      {:ok, _} -> {:error, "Resend would not read #{name}: no domain in the answer"}
      {:error, text} -> {:error, "Resend would not read #{name}: #{text}"}
    end
  end

  defp converge(:probe, _token, nil, want, _base),
    do: {:error, "Resend has no domain #{want.domain}"}

  defp converge(:probe, _token, domain, _want, _base), do: {:ok, domain}

  defp converge(:apply, token, nil, want, base) do
    case call(token, :post, "/domains", %{"name" => want.domain, "region" => want.region}) do
      {:ok, %{"id" => _} = domain} ->
        emit("changed", base |> Map.merge(summary(domain)) |> Map.put("action", "created"))
        {:ok, domain}

      {:ok, _} ->
        {:error, "Resend did not say what it created"}

      {:error, text} ->
        {:error, "Resend would not create #{want.domain}: #{text}"}
    end
  end

  defp converge(:apply, _token, %{"status" => "verified"} = domain, _want, _base),
    do: {:ok, domain}

  defp converge(:apply, token, domain, want, base) do
    case call(token, :post, "/domains/#{domain["id"]}/verify", %{}) do
      {:ok, _} ->
        emit("changed", base |> Map.merge(summary(domain)) |> Map.put("action", "verify"))
        domain(token, domain["id"], want.domain)

      {:error, text} ->
        {:error, "Resend would not verify #{want.domain}: #{text}"}
    end
  end

  defp summary(domain), do: Map.take(domain, ~w(id name status region))

  defp view(record), do: Map.take(record, ~w(record name type value status ttl priority))

  defp call(token, method, path, body \\ nil) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    base = System.get_env("RESEND_API_URL") || @api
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
      {:ok, {{_, status, _}, _headers, reply}} -> answer(status, reply, JSON.decode(reply))
      {:error, reason} -> {:error, "request to #{base} failed: #{inspect(reason)}"}
    end
  end

  defp answer(status, _reply, {:ok, result}) when status in 200..299, do: {:ok, result}

  defp answer(status, _reply, {:ok, %{"message" => message, "name" => name}})
       when is_binary(name),
       do: {:error, "HTTP #{status}: #{message} (#{name})"}

  defp answer(status, _reply, {:ok, %{"message" => message}}),
    do: {:error, "HTTP #{status}: #{message}"}

  defp answer(status, reply, _decoded), do: {:error, "HTTP #{status}: #{reply}"}

  defp http_options("https" <> _),
    do: [timeout: 60_000, ssl: :httpc.ssl_verify_host_options(true)]

  defp http_options(_base), do: [timeout: 60_000]

  @doc "Writes one event as one JSON line on stdout, scrubbed of the Resend key."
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
