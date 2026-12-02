# curl

For an endpoint with no page to look at: an API route, a webhook, or a route
you only need a status code from. For a page someone uses, use the browser
(see SKILL.md), because curl sees neither what renders nor what a click does.

## Rules

- Start the app yourself in the same command as your curl calls, on a port of its own, and kill it before the command ends, because nothing is running for you.
- Use no shell redirection: your shell refuses `>` to a file. Let curl write files itself with `-o`, and write a request body with your write tool, then send it with `-d @file`.
- Keep each curl call on one line and its body in a file once it is longer than a short object, because quoting a long inline body is where calls go wrong.
- Read keys and tokens from the environment or the database, never write one into a file, because a committed key is a leaked key.

## Flags

```
-sS          silent, but show errors
-f           exit 22 on an HTTP 4xx or 5xx
-L           follow redirects
-o FILE      write the body to FILE (-o /dev/null to drop it)
-w FORMAT    print metadata after the transfer, such as '%{http_code}'
-X METHOD    POST, PUT, PATCH, DELETE
-H "K: V"    add a header
-d @file     send the body from a file
--json '{}'  send JSON, setting Content-Type and Accept (curl 7.82+)
-m SECONDS   give up after SECONDS
-i           include the response headers
```

## Patterns

```bash
curl -s -o /dev/null -w '%{http_code}' http://localhost:4123/
curl -sS -H "Authorization: Bearer $TOKEN" http://localhost:4123/api/items
curl -sS --json '{"name":"test"}' http://localhost:4123/api/items
curl -sS -X POST -H "Content-Type: application/json" -d @body.json http://localhost:4123/api/items
curl -sS http://localhost:4123/api/items | jq -r '.items[].name'
curl -sSf -m 15 --retry 3 http://localhost:4123/health
```

Wait for the app before the first call:

```bash
for i in $(seq 1 60); do curl -s -o /dev/null localhost:4123/ && break; sleep 1; done
```

A body file you wrote only to send a request is scratch: delete it before your
turn ends, because a scratch file left in the tree or committed stops the work.
