# The image a phoenix or ash project's CI job runs in (Projects.CiWorkflow):
# Erlang, Elixir, Node, a Postgres of the job's own and what a browser test
# needs, so the CI box holds none of them and no two projects share a
# database. CodeMySpec's own ci builds it on a green main and pushes it to the
# box's registry.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 LC_ALL=C.UTF-8

RUN apt-get update -y && \
    apt-get install -y --no-install-recommends \
      build-essential git curl unzip ca-certificates libssl-dev libncurses-dev \
      autoconf inotify-tools postgresql postgresql-contrib jq ripgrep \
      uuid-runtime age python3 && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# Erlang/OTP and Elixir: Hex's prebuilt Ubuntu 24.04 builds, at the versions
# the generated apps name.
ARG OTP_VERSION=29.1.2
ARG ELIXIR_VERSION=1.20.5
RUN mkdir -p /opt/beam/otp /opt/beam/elixir && cd /opt/beam && \
    curl -fsSL "https://builds.hex.pm/builds/otp/ubuntu-24.04/OTP-${OTP_VERSION}.tar.gz" \
      | tar -xz -C otp --strip-components=1 && \
    (cd otp && ./Install -minimal /opt/beam/otp) && \
    curl -fsSL -o elixir.zip "https://builds.hex.pm/builds/elixir/v${ELIXIR_VERSION}-otp-${OTP_VERSION%%.*}.zip" && \
    unzip -qo elixir.zip -d elixir && rm elixir.zip
ENV PATH=/opt/beam/otp/bin:/opt/beam/elixir/bin:$PATH
# Named, not left to HOME: a job's HOME is the runner's (/github/home), not
# root's. Hex and rebar are the image's; what a job downloads goes to the
# job's cache volumes.
ENV MIX_HOME=/opt/mix HEX_HOME=/cache/hex PLAYWRIGHT_BROWSERS_PATH=/cache/ms-playwright
RUN mix local.hex --force && mix local.rebar --force

ARG JUST_VERSION=1.59.0
RUN curl -fsSL "https://github.com/casey/just/releases/download/${JUST_VERSION}/just-${JUST_VERSION}-$(uname -m)-unknown-linux-musl.tar.gz" \
      | tar -xz -C /usr/local/bin just && just --version

ARG SOPS_VERSION=3.9.4
RUN curl -fsSL -o /usr/local/bin/sops \
      "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.$(dpkg --print-architecture)" && \
    chmod +x /usr/local/bin/sops

# Node, for a project's assets and its browser tests, and what a headless
# Chromium needs from the system. The browser itself is the version the
# project's own Playwright names: it downloads into the job's browser volume
# once.
ARG NODE_MAJOR=24
RUN curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash - && \
    apt-get install -y --no-install-recommends nodejs && \
    npx --yes playwright install-deps chromium && \
    apt-get clean && rm -rf /var/lib/apt/lists/* /root/.npm

# Postgres as the generated apps' tests expect it: user postgres, password
# postgres, on localhost. The job starts it (cms-ci-start).
RUN service postgresql start && \
    su postgres -c "psql -c \"ALTER USER postgres PASSWORD 'postgres'\"" && \
    service postgresql stop
COPY cms-ci-start /usr/local/bin/cms-ci-start

# The checkout is the runner's folder, owned by the box's user, and the job
# is root: git would refuse it as someone else's.
RUN git config --system --add safe.directory '*'
