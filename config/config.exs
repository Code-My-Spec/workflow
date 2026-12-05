import Config

# A line about an added project names it: `project=shop`.
config :logger, :default_formatter, metadata: [:project]

# Run on its own, it serves. Under test it does not: the suite runs beside a
# served instance. As a dependency this file is not read, and it serves nothing.
config :workflow, port: if(config_env() == :test, do: nil, else: 4010)

# Under test, works in flight are kept nowhere a served instance would resume them.
if config_env() == :test,
  do:
    config(:workflow,
      works_dir: Path.join(System.tmp_dir!(), "workflow-test-works"),
      # Seen live: a test took works_dir away while another restarted the app, which
      # then read the real ~/.workflow/config.json and joined its server.
      default_works_dir: Path.join(System.tmp_dir!(), "workflow-test-works"),
      # Each project alone under test: never the real ~/.workflow/machine.
      machine_dir: false
    )
