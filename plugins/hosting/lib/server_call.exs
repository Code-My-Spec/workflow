# Shared by the phoenix plugin's devops tool scripts: the call to the CodeMySpec
# server, the event lines, the exit code. Plain `elixir`, no mix project:
# HTTP through OTP's :httpc, JSON through Elixir's JSON module.
#
# Reads CMS_SERVER_URL and CMS_PROJECT_ID. The bearer token is CMS_TOKEN, else
# the one the project's CMS_DEPLOY_KEY trades for. The token goes into the Authorization header
# and nowhere else; every line written is scrubbed of it. No provider token
# is read or held here: the server attaches its own.

defmodule Devops.ServerCall do
  @moduledoc false

  @doc """
  Arguments as a tool script takes them: the environment's name, then its
  settings, each `key=value` or a bare word. Bare words are
  kept in order under `"words"`.
  """
  def args([environment | words]) when environment != "" do
    {pairs, bare} = Enum.split_with(words, &String.contains?(&1, "="))

    settings =
      pairs
      |> Map.new(fn pair ->
        [key, value] = String.split(pair, "=", parts: 2)
        {key, setting(key, value)}
      end)
      |> Map.put("words", bare)

    {:ok, environment, settings}
  end

  def args(_), do: :usage

  defp setting("ttl", value) do
    case Integer.parse(value) do
      {ttl, ""} -> ttl
      _ -> value
    end
  end

  defp setting(_key, value), do: value

  @doc """
  POSTs `body` to `path`. `{:ok, data}` for a 2xx `{"data": ...}` answer;
  `{:error, text}` otherwise, the text being the server's own words.
  """
  def post(path, body), do: request(:post, path, body)

  @doc "GETs `path`, answered as `post/2` answers."
  def get(path), do: request(:get, path, nil)

  defp request(method, path, body) do
    with {:ok, base} <- env("CMS_SERVER_URL"),
         {:ok, project} <- env("CMS_PROJECT_ID"),
         {:ok, token} <- token(base, project) do
      {:ok, _} = Application.ensure_all_started(:inets)
      {:ok, _} = Application.ensure_all_started(:ssl)

      url = String.to_charlist(String.trim_trailing(base, "/") <> path)

      headers = [
        {~c"authorization", String.to_charlist("Bearer " <> token)},
        {~c"x-project-id", String.to_charlist(project)},
        {~c"accept", ~c"application/json"}
      ]

      request = http_request(method, url, headers, body)

      case :httpc.request(method, request, http_options(base), body_format: :binary) do
        {:ok, {{_, status, _}, _headers, reply}} when status in 200..299 ->
          data(status, reply)

        {:ok, {{_, status, _}, _headers, reply}} ->
          {:error, "HTTP #{status}: #{error_text(reply)}"}

        {:error, reason} ->
          {:error, "Request to #{base} failed: #{inspect(reason)}"}
      end
    else
      {:missing, name} -> {:error, "#{name} is not set"}
      {:error, _text} = error -> error
    end
  end

  @doc """
  The bearer token: CMS_TOKEN (a person's OAuth bearer) when it is set, else
  CMS_DEPLOY_KEY (the project's deploy key, as a CI job holds it) traded once
  per OS process at POST /api/sprite/token for a token bound to the project.
  """
  def token(server, project) do
    case {System.get_env("CMS_TOKEN"), System.get_env("CMS_DEPLOY_KEY")} do
      {token, _} when token not in [nil, ""] -> {:ok, token}
      {_, key} when key not in [nil, ""] -> traded(server, project, key)
      _ -> {:missing, "CMS_TOKEN or CMS_DEPLOY_KEY"}
    end
  end

  defp traded(server, project, key) do
    case :persistent_term.get({__MODULE__, :token, server, project}, nil) do
      nil -> trade(server, project, key)
      token -> {:ok, token}
    end
  end

  defp trade(server, project, key) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    url = String.to_charlist(String.trim_trailing(server, "/") <> "/api/sprite/token")
    headers = [{~c"authorization", String.to_charlist("Bearer " <> key)}]
    request = {url, headers, ~c"application/json", "{}"}

    case :httpc.request(:post, request, http_options(server), body_format: :binary) do
      {:ok, {{_, 200, _}, _headers, reply}} ->
        case JSON.decode(reply) do
          {:ok, %{"access_token" => token}} when is_binary(token) ->
            :persistent_term.put({__MODULE__, :token, server, project}, token)
            {:ok, token}

          _ ->
            {:error, "POST /api/sprite/token answered no access token"}
        end

      {:ok, {{_, status, _}, _headers, reply}} ->
        {:error, "POST /api/sprite/token answered HTTP #{status}: #{error_text(reply)}"}

      {:error, reason} ->
        {:error, "POST /api/sprite/token failed: #{inspect(reason)}"}
    end
  end

  defp data(status, reply) do
    case JSON.decode(reply) do
      {:ok, %{"data" => data}} -> {:ok, data}
      _ -> {:error, "HTTP #{status}: #{reply}"}
    end
  end

  defp http_request(:get, url, headers, _body), do: {url, headers}

  defp http_request(:post, url, headers, body),
    do: {url, headers, ~c"application/json", JSON.encode!(body)}

  defp http_options("https" <> _),
    do: [timeout: 120_000, ssl: :httpc.ssl_verify_host_options(true)]

  defp http_options(_base), do: [timeout: 120_000]

  defp env(name) do
    case System.get_env(name) do
      value when value in [nil, ""] -> {:missing, name}
      value -> {:ok, value}
    end
  end

  defp error_text(body) do
    case JSON.decode(body) do
      {:ok, %{"error" => error}} when is_binary(error) -> error
      {:ok, %{"errors" => errors}} -> JSON.encode!(errors)
      _ -> body
    end
  end

  @doc "Writes one event as one JSON line on stdout, scrubbed of the token."
  def emit(event, fields \\ %{}) do
    fields
    |> Map.put("event", event)
    |> JSON.encode!()
    |> scrub()
    |> IO.puts()
  end

  @doc "The last event and the exit code: 0 on pass, 1 on fail, 2 on usage."
  def finish(:pass, fields), do: halt("pass", fields, 0)
  def finish(:fail, fields), do: halt("fail", fields, 1)
  def finish(:usage, fields), do: halt("fail", fields, 2)

  defp halt(event, fields, code) do
    emit(event, fields)
    System.halt(code)
  end

  @doc "`text` with CMS_TOKEN, CMS_DEPLOY_KEY and any traded token replaced by `[redacted]`."
  def scrub(text) do
    traded =
      for {{__MODULE__, :token, _server, _project}, token} <- :persistent_term.get(), do: token

    secrets = [System.get_env("CMS_TOKEN"), System.get_env("CMS_DEPLOY_KEY") | traded]

    Enum.reduce(secrets, text, fn
      token, text when token in [nil, ""] -> text
      token, text -> String.replace(text, token, "[redacted]")
    end)
  end
end
