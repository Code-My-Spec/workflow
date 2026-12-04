# The TLS tools: tools/tls/kamal-proxy/{probe,apply} call `Devops.Tls.run/2`,
# which does the work itself. There is no CodeMySpec server half.
#
# probe reads the certificate a host serves (a TLS handshake to host:port, no
# verification, so a wrong or expired certificate can still be read) and
# reports its issuer, its expiry and whether it covers the host. It fails when
# the certificate expires within `days` (14), does not cover the host, or
# cannot be read. TLS_CERT_FILE names a PEM file read in place of the
# handshake (the tests' stub for the certificate read); under MIX_ENV=test a
# read with no stub raises instead of connecting.
#
# apply makes kamal-proxy on the environment's box forget its certificate for
# the host and restart, so it asks for a new one, then runs the probe (a few
# times, while the new certificate is issued) and reports the probe's result.
# The box and its ssh key are SSH_PRIVATE_KEY and BOX_HOST (or DEPLOY_HOST) in
# envs/<environment>.enc.env, read with sops (SOPS_AGE_KEY). The key goes into
# a 0600 file for ssh -i, deleted afterwards; no value read from sops is
# printed or written: every line and the CTRF file are scrubbed of them.
#
# Each run writes one CTRF 0.3.0 JSON report, <reportId>.ctrf.json, into
# CTRF_DIR (default .code_my_spec/evidence under the current directory).
# One JSON event per line on stdout; exit 0 pass, 1 fail, 2 usage.

Code.require_file("server_call.exs", __DIR__)

defmodule Devops.Tls do
  @moduledoc false

  require Record

  Record.defrecordp(
    :otp_certificate,
    :OTPCertificate,
    Record.extract(:OTPCertificate, from_lib: "public_key/include/public_key.hrl")
  )

  Record.defrecordp(
    :otp_tbs,
    :OTPTBSCertificate,
    Record.extract(:OTPTBSCertificate, from_lib: "public_key/include/public_key.hrl")
  )

  @names %{
    {2, 5, 4, 3} => "CN",
    {2, 5, 4, 6} => "C",
    {2, 5, 4, 10} => "O",
    {2, 5, 4, 11} => "OU"
  }
  @san {2, 5, 29, 17}
  @certs "/home/kamal-proxy/.config/kamal-proxy/certs"
  @host ~r/\A(?=.{1,253}\z)[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*\z/

  def run(action, argv) do
    tool = "tls/kamal-proxy/#{action}"
    start = now()

    with {:ok, environment, settings} <- Devops.ServerCall.args(argv),
         {:ok, want} <- want(settings) do
      base = %{"tool" => tool, "environment" => environment, "host" => want.host}
      emit("start", base)
      act(action, environment, want, base, start)
    else
      _ ->
        halt(
          "fail",
          %{
            "tool" => tool,
            "message" => "usage: #{action} <environment> host=<name> [port=<port>] [days=<days>]"
          },
          2
        )
    end
  end

  defp want(%{"host" => host} = settings) do
    with true <- host =~ @host,
         {port, ""} <- Integer.parse(Map.get(settings, "port", "443")),
         {days, ""} <- Integer.parse(Map.get(settings, "days", "14")) do
      {:ok, %{host: String.downcase(host), port: port, days: days}}
    else
      _ -> :usage
    end
  end

  defp want(_settings), do: :usage

  defp act(:probe, _environment, want, base, start) do
    {status, fields, test} = probe(want, base)
    finish(status, fields, [test], base, start)
  end

  defp act(:apply, environment, want, base, start) do
    case reissue(environment, want, base) do
      :ok ->
        reissued = test("kamal-proxy reissues #{want.host}", "passed", start, nil)
        {status, fields, probed} = probe_until(want, base, tries(), wait())
        finish(status, fields, [reissued, probed], base, start)

      {:error, text} ->
        reissued = test("kamal-proxy reissues #{want.host}", "failed", start, text)
        finish(:fail, Map.put(base, "message", text), [reissued], base, start)
    end
  end

  # --- probe

  defp probe(want, base) do
    started = now()

    case certificate(want) do
      {:ok, der} ->
        facts = facts(der, want)
        emit("certificate", Map.merge(base, facts))

        case problems(facts, want) do
          [] ->
            message =
              "#{want.host}: #{facts["issuer"]}, expires #{facts["expires"]} (#{facts["days_left"]} days)"

            {:pass, base |> Map.put("message", message) |> Map.put("facts", facts),
             test("probe #{want.host}", "passed", started, nil)}

          problems ->
            message = "#{want.host}: " <> Enum.join(problems, "; ")

            {:fail, base |> Map.put("message", message) |> Map.put("facts", facts),
             test("probe #{want.host}", "failed", started, message)}
        end

      {:error, text} ->
        message = "#{want.host}: no certificate: #{text}"

        {:fail, Map.put(base, "message", message),
         test("probe #{want.host}", "failed", started, message)}
    end
  end

  defp probe_until(want, base, tries, wait) do
    case probe(want, base) do
      {:fail, _fields, _test} when tries > 1 ->
        Process.sleep(wait)
        probe_until(want, base, tries - 1, wait)

      result ->
        result
    end
  end

  defp tries, do: integer_env("TLS_APPLY_TRIES", 6)
  defp wait, do: integer_env("TLS_APPLY_WAIT_MS", 10_000)

  defp integer_env(name, default) do
    case Integer.parse(System.get_env(name) || "") do
      {value, ""} when value > 0 -> value
      _ -> default
    end
  end

  defp certificate(want) do
    case System.get_env("TLS_CERT_FILE") do
      file when file not in [nil, ""] -> read_pem(file)
      _ -> handshake(want)
    end
  end

  defp read_pem(file) do
    with {:ok, pem} <- File.read(file),
         [{:Certificate, der, _} | _] <- :public_key.pem_decode(pem) do
      {:ok, der}
    else
      {:error, reason} -> {:error, "#{file}: #{:file.format_error(reason)}"}
      _ -> {:error, "#{file} holds no certificate"}
    end
  end

  # Under MIX_ENV=test an unstubbed certificate read raises rather than
  # reaching a host, as an unstubbed outside call does per config/test.exs.
  defp handshake(want) do
    if System.get_env("MIX_ENV") == "test" do
      raise "no certificate stub: set TLS_CERT_FILE; under MIX_ENV=test the probe does not connect to #{want.host}:#{want.port}"
    end

    {:ok, _} = Application.ensure_all_started(:ssl)

    options = [
      verify: :verify_none,
      server_name_indication: String.to_charlist(want.host),
      active: false
    ]

    case :ssl.connect(String.to_charlist(want.host), want.port, options, 15_000) do
      {:ok, socket} ->
        result = :ssl.peercert(socket)
        :ssl.close(socket)

        case result do
          {:ok, der} -> {:ok, der}
          {:error, reason} -> {:error, "no peer certificate: #{inspect(reason)}"}
        end

      {:error, reason} ->
        {:error, "TLS handshake with #{want.host}:#{want.port} failed: #{inspect(reason)}"}
    end
  end

  defp facts(der, want) do
    tbs = otp_certificate(:public_key.pkix_decode_cert(der, :otp), :tbsCertificate)
    {:Validity, _not_before, not_after} = otp_tbs(tbs, :validity)

    expires =
      DateTime.from_unix!(:pubkey_cert.time_str_2_gregorian_sec(not_after) - 62_167_219_200)

    names = names(tbs)

    %{
      "issuer" => rdn(otp_tbs(tbs, :issuer)),
      "subject" => rdn(otp_tbs(tbs, :subject)),
      "expires" => DateTime.to_iso8601(expires),
      "days_left" => div(DateTime.diff(expires, DateTime.utc_now()), 86_400),
      "names" => names,
      "covers" => Enum.any?(names, &covers?(&1, want.host))
    }
  end

  # The certificate's DNS names; the subject's CN only when it has none.
  defp names(tbs) do
    sans =
      for {:Extension, @san, _critical, values} <- List.wrap(otp_tbs(tbs, :extensions)),
          {:dNSName, name} <- values,
          do: name |> to_string() |> String.downcase()

    case sans do
      [] ->
        for {"CN", value} <- attributes(otp_tbs(tbs, :subject)), do: String.downcase(value)

      sans ->
        sans
    end
  end

  defp covers?("*." <> rest, host) do
    case String.split(host, ".", parts: 2) do
      [_label, ^rest] -> true
      _ -> false
    end
  end

  defp covers?(name, host), do: name == host

  defp problems(facts, want) do
    Enum.reject(
      [
        if(facts["days_left"] < want.days,
          do: "expires #{facts["expires"]}, within #{want.days} days"
        ),
        if(!facts["covers"],
          do: "does not cover #{want.host} (names: #{Enum.join(facts["names"], ", ")})"
        )
      ],
      &is_nil/1
    )
  end

  defp rdn(name),
    do: Enum.map_join(attributes(name), ", ", fn {key, value} -> "#{key}=#{value}" end)

  defp attributes({:rdnSequence, sets}) do
    for set <- sets,
        {:AttributeTypeAndValue, oid, value} <- set,
        do: {Map.get(@names, oid, Enum.join(Tuple.to_list(oid), ".")), text(value)}
  end

  defp attributes(_), do: []

  defp text({_type, value}), do: text(value)
  defp text(value) when is_list(value), do: List.to_string(value)
  defp text(value) when is_binary(value), do: value
  defp text(value), do: inspect(value)

  # --- apply

  defp reissue(environment, want, base) do
    with {:ok, secrets} <- secrets(environment),
         {:ok, key} <- fetch(secrets, "SSH_PRIVATE_KEY", environment),
         {:ok, box} <- box(secrets, environment) do
      remote =
        "set -e; " <>
          "docker exec kamal-proxy rm -f #{@certs}/#{want.host} #{@certs}/#{want.host}+rsa; " <>
          "docker restart kamal-proxy"

      case ssh(key, box, remote) do
        {:ok, _out} ->
          emit("changed", Map.put(base, "action", "reissued"))
          :ok

        {:error, status, out} ->
          {:error, "ssh to the #{environment} box exited #{status}: #{String.trim(out)}"}
      end
    end
  end

  defp box(secrets, environment) do
    case secrets["BOX_HOST"] || secrets["DEPLOY_HOST"] do
      box when is_binary(box) and box != "" ->
        {:ok, if(String.contains?(box, "@"), do: box, else: "root@" <> box)}

      _ ->
        {:error, "envs/#{environment}.enc.env has no BOX_HOST or DEPLOY_HOST"}
    end
  end

  defp fetch(secrets, name, environment) do
    case secrets[name] do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, "envs/#{environment}.enc.env has no #{name}"}
    end
  end

  # The decrypted file's values are kept in memory only, and each is
  # remembered so that every line written is scrubbed of it.
  defp secrets(environment) do
    file = Path.join("envs", "#{environment}.enc.env")

    cond do
      not File.regular?(file) ->
        {:error, "no file named #{file}"}

      true ->
        case command("sops", ["-d", "--input-type", "dotenv", "--output-type", "json", file]) do
          {:ok, plain} ->
            case JSON.decode(plain) do
              {:ok, %{} = secrets} ->
                remember(Map.values(secrets))
                {:ok, secrets}

              _ ->
                {:error, "sops -d #{file} did not give its keys"}
            end

          {:error, status, err} ->
            {:error, "sops -d #{file} exited #{status}: #{String.trim(err)}"}
        end
    end
  end

  defp ssh(key, box, remote) do
    dir = Path.join(System.tmp_dir!(), "tls-ssh-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    key_file = Path.join(dir, "key")

    try do
      File.write!(key_file, "")
      File.chmod!(key_file, 0o600)
      File.write!(key_file, String.trim_trailing(key, "\n") <> "\n")

      args = [
        "-i",
        key_file,
        "-o",
        "IdentitiesOnly=yes",
        "-o",
        "BatchMode=yes",
        "-o",
        "StrictHostKeyChecking=accept-new",
        "-o",
        "ConnectTimeout=15",
        box,
        remote
      ]

      case System.find_executable("ssh") do
        nil ->
          {:error, 127, "no ssh on PATH"}

        ssh ->
          case System.cmd(ssh, args, stderr_to_stdout: true) do
            {out, 0} -> {:ok, out}
            {out, status} -> {:error, status, out}
          end
      end
    after
      File.rm_rf(dir)
    end
  end

  # stderr is kept apart from stdout, so a decrypted value never reaches an
  # error message.
  defp command(name, args) do
    case System.find_executable(name) do
      nil ->
        {:error, 127, "no #{name} on PATH"}

      exe ->
        err = Path.join(System.tmp_dir!(), "#{name}-#{System.unique_integer([:positive])}.err")

        try do
          {out, status} = System.cmd("sh", ["-c", ~s(exec "$0" "$@" 2>"#{err}"), exe | args])
          stderr = File.read(err) |> elem(1) |> to_string()
          if status == 0, do: {:ok, out}, else: {:error, status, stderr}
        after
          File.rm(err)
        end
    end
  end

  # --- output

  defp remember(values) do
    known = :persistent_term.get({__MODULE__, :secrets}, [])

    new =
      values
      |> Enum.filter(&is_binary/1)
      |> Enum.flat_map(fn value -> [value | String.split(value, ~r/\r?\n/)] end)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(String.length(&1) < 4))

    :persistent_term.put(
      {__MODULE__, :secrets},
      Enum.sort_by(Enum.uniq(known ++ new), &(-String.length(&1)))
    )
  end

  defp scrub(text) do
    {__MODULE__, :secrets}
    |> :persistent_term.get([])
    |> Enum.reduce(Devops.ServerCall.scrub(text), &String.replace(&2, &1, "[redacted]"))
  end

  defp emit(event, fields) do
    fields
    |> Map.put("event", event)
    |> JSON.encode!()
    |> scrub()
    |> IO.puts()
  end

  defp finish(status, fields, tests, base, start) do
    file = ctrf!(base, tests, start)
    fields = Map.put(fields, "ctrf", file)

    case status do
      :pass -> halt("pass", fields, 0)
      :fail -> halt("fail", fields, 1)
    end
  end

  defp halt(event, fields, code) do
    emit(event, fields)
    System.halt(code)
  end

  defp test(name, status, started, message) do
    stop = now()

    %{
      "name" => name,
      "status" => status,
      "duration" => stop - started,
      "start" => started,
      "stop" => stop
    }
    |> then(&if(message, do: Map.put(&1, "message", message), else: &1))
  end

  defp ctrf!(base, tests, start) do
    stop = now()
    id = uuid()
    count = fn status -> Enum.count(tests, &(&1["status"] == status)) end

    report = %{
      "reportFormat" => "CTRF",
      "specVersion" => "0.3.0",
      "reportId" => id,
      "timestamp" => DateTime.to_iso8601(DateTime.utc_now()),
      "generatedBy" => base["tool"],
      "results" => %{
        "tool" => %{"name" => base["tool"]},
        "summary" => %{
          "tests" => length(tests),
          "passed" => count.("passed"),
          "failed" => count.("failed"),
          "skipped" => 0,
          "pending" => 0,
          "other" => 0,
          "start" => start,
          "stop" => stop,
          "duration" => stop - start
        },
        "tests" => tests,
        "environment" => %{
          "extra" => %{"environment" => base["environment"], "host" => base["host"]}
        }
      }
    }

    dir = System.get_env("CTRF_DIR") || Path.join(".code_my_spec", "evidence")
    File.mkdir_p!(dir)
    file = Path.join(dir, "#{id}.ctrf.json")
    File.write!(file, scrub(JSON.encode!(report)))
    file
  end

  defp now, do: System.system_time(:millisecond)

  defp uuid do
    <<a::32, b::16, c::16, d::16, e::48>> = :crypto.strong_rand_bytes(16)
    c = Bitwise.bor(Bitwise.band(c, 0x0FFF), 0x4000)
    d = Bitwise.bor(Bitwise.band(d, 0x3FFF), 0x8000)

    [<<a::32>>, <<b::16>>, <<c::16>>, <<d::16>>, <<e::48>>]
    |> Enum.map_join("-", &Base.encode16(&1, case: :lower))
  end
end
