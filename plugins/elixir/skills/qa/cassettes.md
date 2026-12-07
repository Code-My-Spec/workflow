# Cassettes: answering with what the real service said

Read this when a test goes through code that calls an outside service. The
test cannot reach that service: no network, no keys, and an answer that
changes run to run. A hand-written stub is a guess at the answer, and a guess
passes even when the real answer would break the code. A **cassette** is the
real answer, recorded once and replayed from a committed file.

Always prefer a cassette to a hand-written stub, and prefer `ReqCassette`
(`{:req_cassette, only: :test}`) to rolling your own. Recording suits a
stateless service best: a request that gets the same answer every time (a
lookup, a query, a validation). Where the service keeps state the test must
change across calls (a repository that fills up, a mailbox), a small fake that
holds that state is the better tool.

## Where it goes

- **A test of the client or context** that calls the service wraps the call in `with_cassette/3`.
- **A spec or a journey** never names `Req` or a cassette. The project's fakes module (`JourneyWorld`) plays the cassette, and the spec reaches it through a given or a step.

```elixir
import ReqCassette

@cassette_opts [cassette_dir: "test/cassettes", mode: :replay, filter_request_headers: ["authorization"]]

test "weather: criterion 2 a rainy forecast says so" do
  with_cassette("weather_rain", @cassette_opts, fn plug ->
    assert {:ok, %{summary: "Rain"}} = Weather.forecast("Leeds", plug: plug)
  end)
end
```

The client takes the `plug` as an option, so the test hands it in and sets no
shared state. A client that cannot yet take one is a finding: say so in your
note.

## Recording one

1. **Record against the real service once**, with the mode set to `:record` and the real credentials in the environment, running only that test.
2. **Take out every secret** before committing: filter the auth headers, and read the file for tokens, keys, cookies and personal data. A committed secret is published.
3. **Set the mode back to `:replay`**, so a run with no cassette fails rather than calling out.
4. **Make the test fail first** the way SKILL.md asks: on the criterion, not on a missing cassette.
5. **Commit** the cassette with the test. Check `.gitignore` does not name its folder.

For a failure the criterion is about (a 503, an expired token), record that
answer too when you can make the service give it. When you cannot, write the
cassette by hand from the service's documented error and say so in a comment:
a hand-made cassette is a guess, and the next reader should know which are.

## Rules

- Replay strictly: a request the cassette does not hold fails the test. That is how a new outside call shows up.
- Record an empty answer exactly as it came. The code's handling of `[]` is often what the criterion is about.
- A cassette goes stale when the service changes its answer or the app reads a new field. Record it again; never edit one to make a test pass.
- Delete every scratch script and saved response before your turn ends, because an uncommitted file stops the work.
