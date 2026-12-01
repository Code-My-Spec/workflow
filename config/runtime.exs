import Config

# The release has no source to edit: the port is set from the environment.
if port = System.get_env("WORKFLOW_PORT"), do: config(:workflow, port: String.to_integer(port))

# A second loop on one machine (another project) keeps its config.json, inbox
# and works under its own folder; the machine's cap stays shared.
if home = System.get_env("WORKFLOW_HOME"),
  do: config(:workflow, works_dir: Path.join(Path.expand(home), "works"))
