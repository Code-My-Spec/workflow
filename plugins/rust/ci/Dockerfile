# The image a rust project's CI job runs in (Projects.CiWorkflow): the
# toolchain and the tools the rust and dioxus plugins' recipes call, so
# the CI box holds none of them. CodeMySpec's own ci builds it on a green main
# and pushes it to the box's registry.
#
# The Rust here is only the default: a project's rust-toolchain.toml picks its
# own, which rustup fetches into the job's cargo volume once.
ARG RUST_VERSION=1.100.1
FROM rust:${RUST_VERSION}-slim-bookworm

RUN apt-get update -y && \
    apt-get install -y --no-install-recommends \
      build-essential pkg-config ca-certificates curl git jq perl python3 \
      postgresql postgresql-contrib uuid-runtime && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

ARG JUST_VERSION=1.59.0
RUN curl -fsSL "https://github.com/casey/just/releases/download/${JUST_VERSION}/just-${JUST_VERSION}-$(uname -m)-unknown-linux-musl.tar.gz" \
      | tar -xz -C /usr/local/bin just && just --version

# The tools, at pinned versions, as released binaries where the project ships
# them and built from source where it does not.
ARG BINSTALL_VERSION=1.29.0
ARG DIOXUS_CLI_VERSION=0.7.11
ARG NEXTEST_VERSION=0.9.152
ARG CLIPPY_SARIF_VERSION=0.8.0
RUN curl -fsSL "https://github.com/cargo-bins/cargo-binstall/releases/download/v${BINSTALL_VERSION}/cargo-binstall-$(uname -m)-unknown-linux-musl.tgz" \
      | tar -xz -C /usr/local/cargo/bin cargo-binstall && \
    rustup component add clippy rustfmt rust-analyzer && \
    rustup target add wasm32-unknown-unknown && \
    cargo binstall --no-confirm --locked \
      "dioxus-cli@${DIOXUS_CLI_VERSION}" \
      "cargo-nextest@${NEXTEST_VERSION}" \
      "clippy-sarif@${CLIPPY_SARIF_VERSION}" && \
    rm -rf /usr/local/cargo/registry /usr/local/cargo/git

# A Postgres of the job's own: user postgres, password postgres, on localhost,
# where the scaffold's justfile looks. The job starts it (cms-ci-start).
RUN service postgresql start && \
    su postgres -c "psql -c \"ALTER USER postgres PASSWORD 'postgres'\"" && \
    service postgresql stop
COPY cms-ci-start /usr/local/bin/cms-ci-start

# The checkout is the runner's folder, owned by the box's user, and the job
# is root: git would refuse it as someone else's.
RUN git config --system --add safe.directory '*'

# The job's build output and downloaded crates live on volumes the workflow
# mounts here, so a run compiles only what changed since the last.
ENV CARGO_TARGET_DIR=/cache/target
