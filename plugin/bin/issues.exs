# Issues client: a stdio MCP server for the manager.
#
#   elixir issues.exs
#
# JSON-RPC 2.0, one message per line on stdin and stdout: initialize,
# tools/list, tools/call (and ping). Each tool calls the server's /api/issues
# REST API at CMS_SERVER_URL, with `Authorization: Bearer $CMS_TOKEN` and
# `X-Project-ID: $CMS_PROJECT_ID`:
#
#   list_issues  {status?, severity?}        GET /api/issues?status=&severity=
#                rows of id, title, severity, status, story_number; open
#                (incoming, accepted) when no status; 50 newest, `more` counts the rest
#   get_issue    {id}                        GET /api/issues/:id
#   create_issue {title, description, severity, category?, source_path?}
#                                            POST /api/issues {"issue": {...}}
#   triage_issue {id, status, resolution?}   PUT /api/issues/:id {"issue": {...}}
#
# A 2xx answer is returned as the tool's text, the API's JSON as it came. Any
# other answer is a tool error (isError: true) reading
# `HTTP <status>: <the API's error text>`. The token goes into the request
# header and nowhere else: it is scrubbed from every line written.
#
# stdio is set to unicode, so a reply carrying any character (an em dash in an
# issue's description) is still one valid JSON line. A request gets 5 s to
# connect and 10 s to answer, then is a tool error naming the reason. Each tool
# call is logged as one line to CMS_ISSUES_LOG, by default
# ~/.codemyspec/issues.log.
#
# Plain `elixir`, no mix project: HTTP through OTP's :httpc, JSON through
# Elixir's JSON module.

defmodule Issues.Mcp do
  @moduledoc false

  @protocol "2025-06-18"
  @open_statuses ["incoming", "accepted"]
  @list_limit 50
  @row_fields ["id", "title", "severity", "status", "story_number"]

  @tools [
    %{
      "name" => "list_issues",
      "description" =>
        "List the project's issues, optionally filtered by status and severity. " <>
          "With no status, only open issues (incoming and accepted); dismissed and resolved " <>
          "come back only when asked for by status. Each row has id, title, severity, status " <>
          "and story_number, no description: use get_issue for one issue in full. At most 50 " <>
          "rows, newest first; `more` says how many more matched.",
      "inputSchema" => %{
        "type" => "object",
        "properties" => %{
          "status" => %{
            "type" => "string",
            "description" =>
              "incoming, accepted, dismissed or resolved; omitted means incoming and accepted"
          },
          "severity" => %{
            "type" => "string",
            "description" => "e.g. critical, high, medium, low, info"
          }
        }
      }
    },
    %{
      "name" => "get_issue",
      "description" => "Get one issue by id.",
      "inputSchema" => %{
        "type" => "object",
        "required" => ["id"],
        "properties" => %{"id" => %{"type" => "string"}}
      }
    },
    %{
      "name" => "create_issue",
      "description" => "File an issue.",
      "inputSchema" => %{
        "type" => "object",
        "required" => ["title", "description", "severity"],
        "properties" => %{
          "title" => %{"type" => "string"},
          "description" => %{"type" => "string"},
          "severity" => %{"type" => "string"},
          "category" => %{"type" => "string"},
          "source_path" => %{"type" => "string"}
        }
      }
    },
    %{
      "name" => "triage_issue",
      "description" =>
        "Accept, dismiss or resolve an issue. Dismissed and resolved take a resolution.",
      "inputSchema" => %{
        "type" => "object",
        "required" => ["id", "status"],
        "properties" => %{
          "id" => %{"type" => "string"},
          "status" => %{"type" => "string", "enum" => ["accepted", "dismissed", "resolved"]},
          "resolution" => %{"type" => "string"}
        }
      }
    }
  ]

  def main do
    # Piped stdio starts as latin1: every character past U+00FF would be written
    # as `\x{2014}`, an invalid JSON escape, and the client would never see the
    # answer. Full issues (get_issue) almost always carry one.
    :ok = :io.setopts(:standard_io, encoding: :unicode)
    {:ok, _} = Application.ensure_all_started([:inets, :ssl])
    loop()
  end

  defp loop do
    case IO.read(:stdio, :line) do
      :eof ->
        :ok

      {:error, _} ->
        :ok

      line ->
        line |> String.trim() |> handle_line()
        loop()
    end
  end

  defp handle_line(""), do: :ok

  defp handle_line(line) do
    case JSON.decode(line) do
      {:ok, %{"method" => method} = message} ->
        case {Map.fetch(message, "id"), handle(method, Map.get(message, "params") || %{})} do
          {:error, _} ->
            :ok

          {{:ok, id}, {:ok, result}} ->
            write(%{"jsonrpc" => "2.0", "id" => id, "result" => result})

          {{:ok, id}, {:error, code, text}} ->
            write(error(id, code, text))
        end

      {:ok, _} ->
        :ok

      {:error, _} ->
        write(error(nil, -32700, "Parse error"))
    end
  end

  defp error(id, code, text),
    do: %{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => code, "message" => text}}

  defp write(message), do: IO.write(scrub(JSON.encode!(message)) <> "\n")

  defp handle("initialize", params) do
    {:ok,
     %{
       "protocolVersion" => Map.get(params, "protocolVersion", @protocol),
       "capabilities" => %{"tools" => %{}},
       "serverInfo" => %{"name" => "issues", "version" => "0.1.0"}
     }}
  end

  defp handle("ping", _params), do: {:ok, %{}}
  defp handle("tools/list", _params), do: {:ok, %{"tools" => @tools}}

  defp handle("tools/call", %{"name" => name} = params) do
    args = Map.get(params, "arguments") || %{}
    started = System.monotonic_time(:millisecond)
    result = call(name, args)
    log_call(name, args, result, System.monotonic_time(:millisecond) - started)
    {:ok, result}
  end

  defp handle("notifications/" <> _, _params), do: {:ok, %{}}
  defp handle(method, _params), do: {:error, -32601, "Method not found: #{method}"}

  defp call("list_issues", args) do
    query =
      args
      |> Map.take(["status", "severity"])
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

    path = if query == [], do: "/api/issues", else: "/api/issues?" <> URI.encode_query(query)

    statuses =
      case Map.get(args, "status") do
        status when status in [nil, ""] -> @open_statuses
        status -> [status]
      end

    case request(:get, path, nil) do
      %{"isError" => false, "content" => [%{"text" => body}]} ->
        rows =
          body
          |> JSON.decode!()
          |> Map.get("data", [])
          |> Enum.filter(&(&1["status"] in statuses))
          |> Enum.sort_by(&(&1["inserted_at"] || ""), :desc)

        more = max(length(rows) - @list_limit, 0)

        page =
          rows
          |> Enum.take(@list_limit)
          |> Enum.map(&Map.take(&1, @row_fields))

        result = %{"data" => page, "more" => more}

        result =
          if more > 0,
            do:
              Map.put(result, "note", "#{more} more issues matched; filter by status or severity"),
            else: result

        %{"content" => [%{"type" => "text", "text" => JSON.encode!(result)}], "isError" => false}

      error ->
        error
    end
  end

  defp call("get_issue", %{"id" => id}), do: request(:get, issue_path(id), nil)

  defp call("create_issue", %{"title" => _, "description" => _, "severity" => _} = args) do
    issue = Map.take(args, ["title", "description", "severity", "category", "source_path"])
    request(:post, "/api/issues", %{"issue" => issue})
  end

  defp call("triage_issue", %{"id" => id, "status" => status} = args)
       when status in ["accepted", "dismissed", "resolved"] do
    issue = Map.take(args, ["status", "resolution"])
    request(:put, issue_path(id), %{"issue" => issue})
  end

  defp call(name, _args)
       when name in ["list_issues", "get_issue", "create_issue", "triage_issue"],
       do: tool_error("Invalid arguments for #{name}; see its inputSchema")

  defp call(name, _args), do: tool_error("Unknown tool: #{name}")

  defp issue_path(id), do: "/api/issues/" <> URI.encode_www_form(to_string(id))

  defp request(method, path, body) do
    with {:ok, base} <- env("CMS_SERVER_URL"),
         {:ok, project} <- env("CMS_PROJECT_ID"),
         {:ok, token} <- env("CMS_TOKEN") do
      url = String.to_charlist(String.trim_trailing(base, "/") <> path)

      headers = [
        {~c"authorization", String.to_charlist("Bearer " <> token)},
        {~c"x-project-id", String.to_charlist(project)},
        {~c"accept", ~c"application/json"}
      ]

      req =
        case body do
          nil -> {url, headers}
          body -> {url, headers, ~c"application/json", JSON.encode!(body)}
        end

      case :httpc.request(method, req, http_options(base), body_format: :binary) do
        {:ok, {{_, status, _}, _headers, body}} when status in 200..299 ->
          %{"content" => [%{"type" => "text", "text" => body}], "isError" => false}

        {:ok, {{_, status, _}, _headers, body}} ->
          tool_error("HTTP #{status}: #{error_text(body)}")

        {:error, reason} ->
          tool_error("Request to #{base} failed: #{inspect(reason)}")
      end
    else
      {:missing, name} -> tool_error("#{name} is not set")
    end
  end

  # Well inside the caller's 120 s tool timeout: a server that does not answer
  # is a tool error naming the reason, not a hang.
  defp http_options("https" <> _),
    do: [
      timeout: 10_000,
      connect_timeout: 5_000,
      ssl: :httpc.ssl_verify_host_options(true)
    ]

  defp http_options(_base), do: [timeout: 10_000, connect_timeout: 5_000]

  # One line per tool call in CMS_ISSUES_LOG (default ~/.codemyspec/issues.log),
  # scrubbed of the token. A log that cannot be written never fails the call.
  defp log_call(name, args, result, elapsed_ms) do
    with path when is_binary(path) <- log_path() do
      outcome =
        case result do
          %{"isError" => false} -> "ok"
          %{"content" => [%{"text" => text} | _]} -> "error: " <> text
          _ -> "error"
        end

      line =
        Enum.join(
          [
            DateTime.utc_now() |> DateTime.to_iso8601(),
            System.get_env("CMS_SERVER_URL") || "-",
            name,
            JSON.encode!(Map.take(args, ["id", "status", "severity"])),
            "#{elapsed_ms}ms",
            String.replace(outcome, "\n", " ")
          ],
          " "
        )

      _ = File.mkdir_p(Path.dirname(path))
      _ = File.write(path, scrub(line) <> "\n", [:append])
    end

    :ok
  end

  defp log_path do
    case System.get_env("CMS_ISSUES_LOG") do
      path when path not in [nil, ""] ->
        path

      _ ->
        case System.user_home() do
          nil -> nil
          home -> Path.join([home, ".codemyspec", "issues.log"])
        end
    end
  end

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

  defp tool_error(text),
    do: %{"content" => [%{"type" => "text", "text" => text}], "isError" => true}

  defp scrub(text) do
    case System.get_env("CMS_TOKEN") do
      token when token in [nil, ""] -> text
      token -> String.replace(text, token, "[redacted]")
    end
  end
end

Issues.Mcp.main()
