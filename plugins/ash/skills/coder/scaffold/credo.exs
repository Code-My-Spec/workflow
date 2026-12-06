# Credo's default checks, and the CodeMySpec checks that hold the journey walks
# and the specs: `mix credo --strict` is part of `just certify`.
%{
  configs: [
    %{
      name: "default",
      files: %{
        included: ["lib/", "test/"],
        excluded: [~r"/_build/", ~r"/deps/", ~r"/node_modules/"]
      },
      strict: false,
      checks: %{
        extra: [
          # test/journeys against .code_my_spec/journeys/*.yml: a stage per test, in order.
          {ClientUtils.Check.JourneyCoverage, []},
          # A walk, a spec and their shared steps call only the screens.
          {ClientUtils.Check.WalkReach, []},
          # The project's own cases under test/support `use` a case template
          # and are no test files.
          {Credo.Check.Warning.WrongTestFilename,
           files: %{excluded: ["test/**/*_test.exs", "test/support/**/*.ex"]}}
        ]
      }
    }
  ]
}
