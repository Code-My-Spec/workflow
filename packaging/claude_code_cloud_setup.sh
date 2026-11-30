#!/usr/bin/env bash
# Setup script for a Claude Code cloud environment (claude.ai/code) that runs
# the CodeMySpec loop for the repository the session opens. Paste the whole
# file into the environment's setup-script box. It runs as root on Ubuntu,
# before Claude starts, and its filesystem result is cached between sessions.
#
# It installs Erlang/OTP and Elixir, builds the loop's release from this
# public repository at a tag, adds the packaged plugin and instructions from
# the same release, and installs /usr/local/bin/codemyspec-cloud-session, a
# SessionStart hook that writes the loop's config, signs it in and starts it.
# Nothing in your repository has to change.
#
# Environment variables (set them in the environment, not here; they are not
# visible to this script, only to the session hook):
#   CMS_PROJECT_ID    the project's id on the server; only needed where the
#                     checkout's .code_my_spec/config.yml has no project_id
#   CMS_SERVER_URL    default wss://codemyspec.com/socket/websocket
# Nothing secret goes in the environment: each session signs in with the
# device flow, and the person approves it when the session starts.
#
# Network: the script downloads from builds.hex.pm, repo.hex.pm and hex.pm,
# clones from github.com, and the loop dials the server.
# Allow those hosts, or use Full network access.
#
# To pin a version, change WORKFLOW_VERSION below (for example 3.0.28).
set -euo pipefail
export LANG=C.UTF-8 LC_ALL=C.UTF-8 ELIXIR_ERL_OPTIONS="+fnu"
# A cloud session reaches the network through a proxy with its own CA.
[ -f /root/.ccr/ca-bundle.crt ] && export HEX_CACERTS_PATH=/root/.ccr/ca-bundle.crt

WORKFLOW_VERSION=latest
OTP_VERSION=29.1.2
ELIXIR_VERSION=1.20.5
REPO=https://github.com/Code-My-Spec/workflow

mkdir -p "$HOME/.codemyspec"
exec > >(tee -a "$HOME/.codemyspec/cloud-setup.log") 2>&1
trap 'status=$?; echo "ERROR: cloud setup failed at line $LINENO (exit $status); see ~/.codemyspec/cloud-setup.log" >&2; exit "$status"' ERR

export DEBIAN_FRONTEND=noninteractive
# apt is best effort: a limited network may block the Ubuntu archive.
apt-get update -qq >/dev/null 2>&1 || true
apt-get install -y -qq curl ca-certificates git just unzip >/dev/null 2>&1 \
  || echo "WARN: apt could not install curl, git, just or unzip"

if [ ! -x /opt/otp/bin/erl ]; then
  # Install fixes paths up in place: its root must be the unpacked directory.
  mkdir -p /opt/otp
  curl -fsSL "https://builds.hex.pm/builds/otp/ubuntu-24.04/OTP-${OTP_VERSION}.tar.gz" \
    | tar xz -C /opt/otp --strip-components=1
  (cd /opt/otp && ./Install -minimal /opt/otp >/dev/null)
fi

if [ ! -x /opt/elixir/bin/elixir ]; then
  curl -fsSL -o /tmp/elixir.zip "https://builds.hex.pm/builds/elixir/v${ELIXIR_VERSION}-otp-29.zip"
  mkdir -p /opt/elixir
  if command -v unzip >/dev/null; then
    unzip -qo /tmp/elixir.zip -d /opt/elixir
  else
    python3 -c 'import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' \
      /tmp/elixir.zip /opt/elixir
  fi
  chmod +x /opt/elixir/bin/*
fi

# Symlinks, not a profile PATH: hooks inherit Claude's environment, which no
# login profile touches.
for b in /opt/otp/bin/* /opt/elixir/bin/*; do ln -sf "$b" /usr/local/bin/; done

if [ ! -x /opt/codemyspec/bin/workflow ]; then
  if [ "$WORKFLOW_VERSION" = latest ]; then
    # By git: the session's proxy refuses the releases page (403).
    tag="$(git ls-remote --tags --refs "$REPO" | sed 's#.*refs/tags/##' | grep -E '^v[0-9]' | sort -V | tail -1)"
  else
    tag="v${WORKFLOW_VERSION#v}"
  fi
  [ -n "$tag" ] || { echo "ERROR: could not find the loop's latest release" >&2; exit 1; }

  src="$(mktemp -d)"
  # The tag itself is cloned: the release reads its version from it.
  git clone -q --depth 1 --branch "$tag" "$REPO" "$src"
  (
    cd "$src"
    export MIX_ENV=prod MIX_HOME=/opt/mix HEX_HOME=/opt/hex
    mix local.hex --force >/dev/null
    mix local.rebar --force >/dev/null
    # Seen live: every Hex fetch failed for longer than three quick tries.
    for i in 1 2 3 4 5 6 7; do
      mix deps.get --only prod >/dev/null && break
      [ "$i" = 7 ] && exit 1
      echo "WARN: mix deps.get failed (attempt $i), retrying"; sleep $((i * 15))
    done
    mix release --overwrite --path /opt/codemyspec >/dev/null
  )
  rm -rf "$src"

  # The plugin and instructions come from the `dist` branch's tag for this
  # version, by git: the session's proxy refuses a release's tarball (403).
  dist="$(mktemp -d)"
  git clone -q --depth 1 --branch "dist-$tag" "$REPO" "$dist"
  rm -rf /opt/codemyspec/plugin
  cp -R "$dist/plugin" "$dist/instructions.md" /opt/codemyspec/
  rm -rf "$dist"
fi
ln -sf /opt/codemyspec/bin/workflow /usr/local/bin/workflow
# A file can exist and still fail to load; prove the release runs.
workflow version

cat > /usr/local/bin/codemyspec-cloud-session <<'SESSION'
#!/usr/bin/env bash
# SessionStart hook: writes the loop's config for this checkout, starts its
# sign-in, and starts the loop once the person has approved. It tells the
# agent the outcome through additionalContext and never blocks the session.
cat >/dev/null
[ "${CLAUDE_CODE_REMOTE:-}" = "true" ] || exit 0

export PATH="/usr/local/bin:$PATH" LANG=C.UTF-8 LC_ALL=C.UTF-8
root="${CLAUDE_PROJECT_DIR:-$PWD}"
server="${CMS_SERVER_URL:-wss://codemyspec.com/socket/websocket}"
state="$HOME/.codemyspec"
log="$state/cloud-session.log"
mkdir -p "$state"

say() {  # the hook's result for the agent
  python3 -c 'import json,sys; print(json.dumps({"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":sys.argv[1]}}))' "$1"
  exit 0
}

[ -x /opt/codemyspec/bin/workflow ] || say "The CodeMySpec loop is NOT installed: the environment's setup script did not finish. Tell the user; details are in ~/.codemyspec/cloud-setup.log."
# The project's id: the environment's, else the checkout's own config.
project="${CMS_PROJECT_ID:-$(sed -n 's/^project_id:[[:space:]]*//p' "$root/.code_my_spec/config.yml" 2>/dev/null | tr -d "\"'" | head -1)}"
[ -n "$project" ] || say "The CodeMySpec loop is NOT started: the checkout has no project_id in .code_my_spec/config.yml and the environment has no CMS_PROJECT_ID. Tell the user to set one."

start() { (cd "$root" && setsid nohup workflow start >>"$state/loop.out" 2>&1 </dev/null &); }

# Never overwrites a config that is already there.
(cd "$root" && workflow init --repo "$root" --server "$server" --project "$project") >>"$log" 2>&1 || true

if workflow pid >/dev/null 2>&1; then
  say "The CodeMySpec loop is already running for $root."
fi

if ls "$state"/harness_oauth_*.json >/dev/null 2>&1; then
  start
  say "The CodeMySpec loop is signed in and starting for $root. Pass the person's work on with the CodeMySpec connector's ask_manager."
fi

# Not signed in: sign-in prints where to approve, waits for the approval, and
# the loop starts when it returns.
: > "$state/sign-in.out"
(
  if workflow sign-in >>"$state/sign-in.out" 2>&1; then start; fi
) </dev/null >/dev/null 2>&1 &
for _ in $(seq 1 20); do
  grep -q '^Open ' "$state/sign-in.out" 2>/dev/null && break
  sleep 1
done
line="$(grep -m1 '^Open ' "$state/sign-in.out" 2>/dev/null || true)"
[ -n "$line" ] || say "The CodeMySpec loop could NOT begin signing in to $server. Tell the user; details are in $state/sign-in.out."
say "The CodeMySpec loop is installed but NOT signed in. Tell the user, word for word: $line. It starts by itself once they approve; nothing else is needed from them."
SESSION
bash -n /usr/local/bin/codemyspec-cloud-session
chmod +x /usr/local/bin/codemyspec-cloud-session

# Register the hook for whichever user Claude runs as, merged into any
# settings already there.
for home in /root /home/*; do
  [ -d "$home" ] || continue
  mkdir -p "$home/.claude"
  settings="$home/.claude/settings.json"
  [ -f "$settings" ] || echo '{}' > "$settings"
  python3 - "$settings" <<'PY'
import json, sys
path = sys.argv[1]
settings = json.load(open(path))
starts = settings.setdefault("hooks", {}).setdefault("SessionStart", [])
if "codemyspec-cloud-session" not in json.dumps(starts):
    starts.append({"hooks": [{"type": "command", "command": "/usr/local/bin/codemyspec-cloud-session", "timeout": 60}]})
json.dump(settings, open(path, "w"), indent=2)
PY
  chown -R "$(stat -c %U "$home")" "$home/.claude" 2>/dev/null || true
done

echo "codemyspec cloud setup done: $(workflow version)"
