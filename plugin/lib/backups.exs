# The backups tool: tools/backups/hetzner/probe calls `Devops.Backups.run/1`,
# which reads the backup bucket on Hetzner's object storage (S3) itself. There
# is no CodeMySpec server half and no apply: the backup and its restore check
# run in the scheduled backup.yml, which writes a proof to
# verified/<environment>-<stamp>.sql.gz.proof only when a restore of the
# stored dump counted the rows the dump held. This only reads those proofs.
#
# The keys, HETZNER_STORAGE_ACCESS_KEY_ID and HETZNER_STORAGE_SECRET_ACCESS_KEY,
# come only from the environment's sops file: set in the environment (as our
# actions set them from it), else decrypted from envs/<environment>.enc.env in
# the current directory with sops. Without them it fails before calling Hetzner. The keys only
# sign requests (AWS Signature V4): every line written is scrubbed of them.
# HETZNER_STORAGE_URL overrides the endpoint,
# https://<location>.your-objectstorage.com (the tests point it at a stub).
#
# Settings: bucket=<name> is required, location=<location> defaults to fsn1.
# The probe passes when the newest proof (by its stamp) has restored_rows equal
# to rows and a verified_at no older than 26 hours. One event per line:
# `start`, then `pass` or `fail`; the result is also written as a CTRF report
# to .code_my_spec/evidence/<reportId>.ctrf.json under the working directory.

Code.require_file("server_call.exs", __DIR__)

defmodule Devops.Backups do
  @moduledoc false

  @tool "backups/hetzner/probe"
  @keys ~w(HETZNER_STORAGE_ACCESS_KEY_ID HETZNER_STORAGE_SECRET_ACCESS_KEY)
  @empty_sha256 "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  @max_age_hours 26

  def run(argv) do
    Process.put(:backups_start, System.system_time(:millisecond))

    with {:ok, environment, settings} <- Devops.ServerCall.args(argv),
         {:ok, want} <- want(settings) do
      base = %{"tool" => @tool, "environment" => environment}
      emit("start", Map.merge(base, %{"bucket" => want.bucket, "location" => want.location}))

      case secrets(environment) do
        :ok -> probe(want, base)
        {:error, text} -> finish(:fail, Map.put(base, "message", text))
      end
    else
      _ ->
        finish(:usage, %{
          "tool" => @tool,
          "message" => "usage: probe <environment> bucket=<name> [location=<location>]"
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

  # The keys: both already in the environment (our actions put them there from
  # the environment's sops file), else decrypted here from
  # envs/<environment>.enc.env in the current directory with sops. Held in
  # this process only, never written back to the environment.
  defp secrets(environment) do
    case Enum.map(@keys, &System.get_env/1) do
      [id, secret] when id not in [nil, ""] and secret not in [nil, ""] ->
        hold(id, secret)

      _ ->
        environment |> sops_file() |> decrypt()
    end
  end

  defp sops_file(environment), do: Path.join("envs", "#{environment}.enc.env")

  defp decrypt(file) do
    with true <-
           File.regular?(file) ||
             {:error, "#{file} not found and #{Enum.join(@keys, ", ")} not set"},
         sops when is_binary(sops) <-
           System.find_executable("sops") || {:error, "no sops on PATH to decrypt #{file}"},
         {out, 0} <-
           System.cmd(sops, ["-d", "--input-type", "dotenv", "--output-type", "dotenv", file]) do
      values =
        for line <- String.split(out, "\n", trim: true),
            [k, v] <- [String.split(line, "=", parts: 2)],
            into: %{},
            do: {String.trim(k), String.trim(v)}

      case Enum.map(@keys, &Map.get(values, &1)) do
        [id, secret] when id not in [nil, ""] and secret not in [nil, ""] ->
          hold(id, secret)

        _ ->
          {:error, "#{file} does not hold #{Enum.join(@keys, " and ")}"}
      end
    else
      {:error, text} -> {:error, text}
      {_out, status} -> {:error, "sops -d #{file} exited #{status}"}
    end
  end

  defp hold(id, secret) do
    Process.put(:backups_keys, [id, secret])
    :ok
  end

  defp held, do: Process.get(:backups_keys, [])

  defp probe(want, base) do
    with {:ok, keys} <- proofs(want, nil, []),
         {:ok, key} <- newest(keys, want),
         {:ok, body} <- read(want, key),
         {:ok, proof} <- parse(key, body),
         :ok <- check(proof) do
      finish(
        :pass,
        base
        |> Map.put("message", "#{key} restored #{proof.rows} rows #{proof.age_hours}h ago")
        |> Map.put("facts", facts(key, proof))
      )
    else
      {:error, text} ->
        finish(:fail, Map.put(base, "message", text))

      {:error, text, key, proof} ->
        finish(:fail, base |> Map.put("message", text) |> Map.put("facts", facts(key, proof)))
    end
  end

  defp facts(key, proof),
    do: %{
      "proof" => key,
      "rows" => proof.rows,
      "restored_rows" => proof.restored_rows,
      "verified_at" => proof.verified_at
    }

  # Every key under verified/ ending .proof (S3's ListObjectsV2, paged).
  defp proofs(want, token, acc) do
    query =
      [{"list-type", "2"}, {"prefix", "verified/"}] ++
        if(token, do: [{"continuation-token", token}], else: [])

    case call(want, "/#{want.bucket}/", query) do
      {200, body} ->
        keys = for [_, key] <- Regex.scan(~r{<Key>([^<]+)</Key>}, body), do: key
        acc = acc ++ Enum.filter(keys, &String.ends_with?(&1, ".proof"))

        case Regex.run(~r{<NextContinuationToken>([^<]+)</NextContinuationToken>}, body,
               capture: :all_but_first
             ) do
          [next] when next != token -> proofs(want, next, acc)
          _ -> {:ok, acc}
        end

      {status, body} ->
        {:error, "Hetzner refused to list #{want.bucket}: #{said(status, body)}"}
    end
  end

  # Proof names carry the backup's UTC stamp, so the greatest name is the newest.
  defp newest([], want),
    do: {:error, "#{want.bucket} holds no verified/*.proof: no backup has been proved"}

  defp newest(keys, _want), do: {:ok, Enum.max_by(keys, &stamp/1)}

  defp stamp(key) do
    case Regex.run(~r/(\d{8}T\d{6}Z)\.sql\.gz\.proof$/, key, capture: :all_but_first) do
      [stamp] -> {stamp, key}
      _ -> {"", key}
    end
  end

  defp read(want, key) do
    case call(
           want,
           "/#{want.bucket}/" <> Enum.map_join(String.split(key, "/"), "/", &encode/1),
           []
         ) do
      {200, body} -> {:ok, body}
      {status, body} -> {:error, "Hetzner refused to read #{key}: #{said(status, body)}"}
    end
  end

  defp parse(key, body) do
    fields =
      for line <- String.split(body, "\n", trim: true),
          [k, v] <- [String.split(line, "=", parts: 2)],
          into: %{},
          do: {String.trim(k), String.trim(v)}

    with {rows, ""} <- Integer.parse(Map.get(fields, "rows", "")),
         {restored, ""} <- Integer.parse(Map.get(fields, "restored_rows", "")),
         {:ok, at, _} <- DateTime.from_iso8601(Map.get(fields, "verified_at", "")) do
      {:ok,
       %{
         key: key,
         rows: rows,
         restored_rows: restored,
         verified_at: DateTime.to_iso8601(at),
         age_hours: div(DateTime.diff(DateTime.utc_now(), at, :second), 3600),
         age_seconds: DateTime.diff(DateTime.utc_now(), at, :second)
       }}
    else
      _ -> {:error, "#{key} is not a proof: it needs rows, restored_rows and verified_at"}
    end
  end

  defp check(%{rows: rows, restored_rows: restored} = proof) when rows != restored,
    do: {:error, "#{proof.key} restored #{restored} rows of #{rows}", proof.key, proof}

  defp check(proof) do
    if proof.age_seconds > @max_age_hours * 3600,
      do:
        {:error,
         "#{proof.key} was verified #{proof.age_hours}h ago, older than #{@max_age_hours}h",
         proof.key, proof},
      else: :ok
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

  # A path-style S3 GET, signed with AWS Signature V4 for service s3 and the
  # location as region. `{status, body}`; `{0, text}` when the request fails.
  defp call(want, path, query) do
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

    query =
      query
      |> Enum.sort()
      |> Enum.map_join("&", fn {k, v} -> "#{encode(k)}=#{encode(v)}" end)

    headers = sign(host, path, query, want.location)

    url =
      String.to_charlist(
        "#{uri.scheme}://#{host}#{path}" <> if(query == "", do: "", else: "?" <> query)
      )

    headers = for {k, v} <- headers, do: {String.to_charlist(k), String.to_charlist(v)}

    case :httpc.request(:get, {url, headers}, http_options(uri.scheme), body_format: :binary) do
      {:ok, {{_, status, _}, _headers, reply}} -> {status, to_string(reply)}
      {:error, reason} -> {0, "request to #{base} failed: #{inspect(reason)}"}
    end
  end

  defp encode(text), do: URI.encode(text, &URI.char_unreserved?/1)

  defp sign(host, path, query, region) do
    [key_id, secret] = held()
    now = DateTime.utc_now()
    stamp = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    day = Calendar.strftime(now, "%Y%m%d")

    headers = [{"host", host}, {"x-amz-content-sha256", @empty_sha256}, {"x-amz-date", stamp}]
    signed = Enum.map_join(headers, ";", &elem(&1, 0))

    canonical =
      Enum.join(
        [
          "GET",
          path,
          query,
          Enum.map_join(headers, "", fn {k, v} -> "#{k}:#{v}\n" end),
          signed,
          @empty_sha256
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
    (held() ++ Enum.map(@keys, &System.get_env/1))
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.reduce(text, &String.replace(&2, &1, "[redacted]"))
  end

  defp finish(:pass, fields), do: halt("pass", fields, 0)
  defp finish(:fail, fields), do: halt("fail", fields, 1)
  defp finish(:usage, fields), do: halt("fail", fields, 2)

  defp halt(event, fields, code) do
    emit(event, fields)
    ctrf!(event, fields)
    System.halt(code)
  end

  # The result as a CTRF report (Common Test Report Format 0.3.0), one test
  # for this probe, at .code_my_spec/evidence/<reportId>.ctrf.json under the
  # directory it runs in, scrubbed of the storage keys like every line.
  defp ctrf!(event, fields) do
    stop = System.system_time(:millisecond)
    start = Process.get(:backups_start, stop)
    status = if event == "pass", do: "passed", else: "failed"
    id = uuid()

    test =
      %{
        "name" => "#{@tool} #{Map.get(fields, "environment", "")}" |> String.trim(),
        "status" => status,
        "duration" => stop - start,
        "suite" => [@tool]
      }
      |> Map.merge(if status == "failed", do: %{"message" => fields["message"]}, else: %{})
      |> Map.merge(if fields["facts"], do: %{"extra" => fields["facts"]}, else: %{})

    report = %{
      "reportFormat" => "CTRF",
      "specVersion" => "0.3.0",
      "reportId" => id,
      "timestamp" => DateTime.to_iso8601(DateTime.utc_now()),
      "generatedBy" => @tool,
      "results" => %{
        "tool" => %{"name" => @tool},
        "summary" => %{
          "tests" => 1,
          "passed" => if(status == "passed", do: 1, else: 0),
          "failed" => if(status == "failed", do: 1, else: 0),
          "skipped" => 0,
          "pending" => 0,
          "other" => 0,
          "start" => start,
          "stop" => stop,
          "duration" => stop - start
        },
        "tests" => [test]
      }
    }

    path = Path.join([File.cwd!(), ".code_my_spec/evidence", id <> ".ctrf.json"])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, report |> JSON.encode!() |> scrub())
  end

  defp uuid do
    <<a::32, b::16, _::4, c::12, _::2, d::62>> = :crypto.strong_rand_bytes(16)

    <<a::32, b::16, 4::4, c::12, 2::2, d::62>>
    |> Base.encode16(case: :lower)
    |> then(fn <<p1::binary-8, p2::binary-4, p3::binary-4, p4::binary-4, p5::binary-12>> ->
      Enum.join([p1, p2, p3, p4, p5], "-")
    end)
  end
end
