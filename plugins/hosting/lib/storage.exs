# The storage tools: tools/storage/hetzner/{probe,apply} call
# `Devops.Storage.run/2`, which calls Hetzner's object storage (S3) itself.
# There is no CodeMySpec server half.
#
# Reads HETZNER_STORAGE_ACCESS_KEY_ID and HETZNER_STORAGE_SECRET_ACCESS_KEY from
# the environment (in our actions they come from the environment's sops file)
# and fails naming any that is not set, before calling Hetzner. The keys only sign requests (AWS
# Signature V4): every line written is scrubbed of them. HETZNER_STORAGE_URL
# overrides the endpoint, https://<location>.your-objectstorage.com (the tests
# point it at recorded Hetzner responses).
#
# Settings: bucket=<name> is required, location=<location> defaults to fsn1.
# The probe passes when the keys list the bucket among the buckets they own
# and the bucket answers them (HEAD 200). The apply creates the bucket when it
# is missing and changes nothing when the probe passes; keys are never made,
# rotated or replaced (Hetzner issues them only in its console). One event per
# line: `start`, a `changed` per bucket created (apply only), then `pass` or
# `fail`.

Code.require_file("server_call.exs", __DIR__)

defmodule Devops.Storage do
  @moduledoc false

  @keys ~w(HETZNER_STORAGE_ACCESS_KEY_ID HETZNER_STORAGE_SECRET_ACCESS_KEY)
  @empty_sha256 "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

  def run(action, argv) do
    tool = "storage/hetzner/#{action}"

    with {:ok, environment, settings} <- Devops.ServerCall.args(argv),
         {:ok, want} <- want(settings) do
      base = %{"tool" => tool, "environment" => environment}
      emit("start", Map.merge(base, %{"bucket" => want.bucket, "location" => want.location}))

      case Enum.filter(@keys, &(System.get_env(&1) in [nil, ""])) do
        [] ->
          act(action, Map.put(want, :environment, environment), base)

        missing ->
          finish(
            :fail,
            Map.put(
              base,
              "message",
              "#{Enum.join(missing, ", ")} not set: the Hetzner object-storage keys these tools sign with"
            )
          )
      end
    else
      _ ->
        finish(:usage, %{
          "tool" => tool,
          "message" => "usage: #{action} <environment> bucket=<name> [location=<location>]"
        })
    end
  end

  defp want(%{"bucket" => bucket} = settings) when bucket != "" do
    location = Map.get(settings, "location", "fsn1")

    if Regex.match?(~r/^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$/, bucket) and
         Regex.match?(~r/^[a-z0-9]+$/, location),
       do: {:ok, %{bucket: bucket, location: location}},
       else: :usage
  end

  defp want(_settings), do: :usage

  defp act(action, want, base) do
    with {:ok, owned} <- owned(want),
         {:ok, changed} <- converge(action, want, owned),
         :ok <- answers(want, changed != []) do
      for change <- changed, do: emit("changed", Map.merge(base, change))

      finish(
        :pass,
        base
        |> Map.put("message", "#{want.bucket} exists and the #{want.environment} keys reach it")
        |> Map.put("facts", %{"bucket" => want.bucket, "location" => want.location})
      )
    else
      {:error, text} -> finish(:fail, Map.put(base, "message", text))
    end
  end

  # Whether the bucket is among those the keys own (S3's ListBuckets).
  defp owned(want) do
    case call(want, :get, "/") do
      {200, body} ->
        names = for [_, name] <- Regex.scan(~r{<Bucket>\s*<Name>([^<]+)</Name>}, body), do: name
        {:ok, want.bucket in names}

      {status, body} ->
        {:error, "Hetzner refused the #{want.environment} storage keys: #{said(status, body)}"}
    end
  end

  defp converge(:probe, want, false),
    do: {:error, "#{want.bucket} is not a bucket the #{want.environment} keys own"}

  defp converge(_action, _want, true), do: {:ok, []}

  defp converge(:apply, want, false) do
    body =
      ~s(<CreateBucketConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/">) <>
        "<LocationConstraint>#{want.location}</LocationConstraint></CreateBucketConfiguration>"

    case call(want, :put, "/#{want.bucket}/", body) do
      {200, _} ->
        {:ok, [%{"bucket" => want.bucket, "action" => "created"}]}

      {409, reply} ->
        if reply =~ "BucketAlreadyOwnedByYou",
          do: {:ok, [%{"bucket" => want.bucket, "action" => "adopted"}]},
          else: {:error, "Hetzner refused to create #{want.bucket}: #{said(409, reply)}"}

      {status, reply} ->
        {:error, "Hetzner refused to create #{want.bucket}: #{said(status, reply)}"}
    end
  end

  # The bucket answers the keys. A new bucket is listed at once but answers
  # 404 or 403 for about a second, so after a create this waits for it.
  defp answers(want, created?, attempts \\ 20) do
    case call(want, :head, "/#{want.bucket}/") do
      {200, _} ->
        :ok

      {status, _} when created? and attempts > 1 and status in [403, 404] ->
        Process.sleep(500)
        answers(want, created?, attempts - 1)

      {status, body} ->
        {:error,
         "Hetzner refused the #{want.environment} storage keys on #{want.bucket}: #{said(status, body)}"}
    end
  end

  defp said(status, body) do
    code = Regex.run(~r{<Code>([^<]*)</Code>}, body || "", capture: :all_but_first)
    message = Regex.run(~r{<Message>([^<]*)</Message>}, body || "", capture: :all_but_first)

    case {code, message} do
      {[code], [message]} -> "HTTP #{status}: #{code}: #{message}"
      {[code], nil} -> "HTTP #{status}: #{code}"
      _ when status == 0 -> body
      _ -> "HTTP #{status}"
    end
  end

  # Path-style S3, signed with AWS Signature V4 for service s3 and the
  # location as region. `{status, body}`; `{0, text}` when the request fails.
  defp call(want, method, path, body \\ "") do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    base =
      String.trim_trailing(
        System.get_env("HETZNER_STORAGE_URL") || "https://#{want.location}.your-objectstorage.com",
        "/"
      )

    uri = URI.parse(base)

    host =
      if uri.port == URI.default_port(uri.scheme), do: uri.host, else: "#{uri.host}:#{uri.port}"

    path = (uri.path || "") <> path
    headers = sign(method, host, path, body, want.location)
    url = String.to_charlist("#{uri.scheme}://#{host}#{path}")
    headers = for {k, v} <- headers, do: {String.to_charlist(k), String.to_charlist(v)}

    request =
      if method == :put,
        do: {url, headers, ~c"application/xml", body},
        else: {url, headers}

    case :httpc.request(method, request, http_options(uri.scheme), body_format: :binary) do
      {:ok, {{_, status, _}, _headers, reply}} -> {status, to_string(reply)}
      {:error, reason} -> {0, "request to #{base} failed: #{inspect(reason)}"}
    end
  end

  defp sign(method, host, path, body, region) do
    [key_id, secret] = Enum.map(@keys, &System.get_env/1)
    now = DateTime.utc_now()
    stamp = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    day = Calendar.strftime(now, "%Y%m%d")
    payload = if body == "", do: @empty_sha256, else: hex(:crypto.hash(:sha256, body))

    headers = [{"host", host}, {"x-amz-content-sha256", payload}, {"x-amz-date", stamp}]
    signed = Enum.map_join(headers, ";", &elem(&1, 0))

    canonical =
      Enum.join(
        [
          method |> Atom.to_string() |> String.upcase(),
          path,
          "",
          Enum.map_join(headers, "", fn {k, v} -> "#{k}:#{v}\n" end),
          signed,
          payload
        ],
        "\n"
      )

    scope = "#{day}/#{region}/s3/aws4_request"

    to_sign =
      Enum.join(["AWS4-HMAC-SHA256", stamp, scope, hex(:crypto.hash(:sha256, canonical))], "\n")

    signing_key =
      Enum.reduce([day, region, "s3", "aws4_request"], "AWS4" <> secret, &hmac(&2, &1))

    signature = hex(hmac(signing_key, to_sign))

    authorization =
      "AWS4-HMAC-SHA256 Credential=#{key_id}/#{scope}, SignedHeaders=#{signed}, Signature=#{signature}"

    [{"authorization", authorization} | headers]
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
  defp hex(bytes), do: Base.encode16(bytes, case: :lower)

  defp http_options("https"), do: [timeout: 60_000, ssl: :httpc.ssl_verify_host_options(true)]
  defp http_options(_scheme), do: [timeout: 60_000]

  @doc "Writes one event as one JSON line on stdout, scrubbed of the storage keys."
  def emit(event, fields) do
    fields
    |> Map.put("event", event)
    |> JSON.encode!()
    |> scrub()
    |> IO.puts()
  end

  defp scrub(text) do
    Enum.reduce(@keys, text, fn name, text ->
      case System.get_env(name) do
        value when value in [nil, ""] -> text
        value -> String.replace(text, value, "[redacted]")
      end
    end)
  end

  defp finish(:pass, fields), do: halt("pass", fields, 0)
  defp finish(:fail, fields), do: halt("fail", fields, 1)
  defp finish(:usage, fields), do: halt("fail", fields, 2)

  defp halt(event, fields, code) do
    emit(event, fields)
    System.halt(code)
  end
end
