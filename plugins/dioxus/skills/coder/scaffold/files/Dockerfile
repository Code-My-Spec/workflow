# Yours to change. One image serves every environment: APP_ENV picks which
# encrypted environment it decrypts at boot (bin/server).
#
# Build stage. ARG-driven versions, and nothing that names an architecture, so
# the same file builds for amd64 and arm64: the deploy box may be either.
# The same Rust as rust-toolchain.toml.
ARG RUST_VERSION=1.100.1
ARG DEBIAN_VERSION=bookworm

FROM rust:${RUST_VERSION}-slim-${DEBIAN_VERSION} AS builder

RUN apt-get update -y && \
    apt-get install -y build-essential pkg-config curl ca-certificates && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# sops, fetched here so the runtime stage needs no download tooling of its own.
# The container decrypts its own environment at boot, which is what makes
# SOPS_AGE_KEY the only secret the deploy has to carry.
ARG SOPS_VERSION=3.9.4
RUN curl -fsSL -o /usr/local/bin/sops \
      "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.$(dpkg --print-architecture)" && \
    chmod +x /usr/local/bin/sops && \
    sops --version --disable-version-check

# The browser half's target, and dx, which builds both halves: its released
# binary at a pinned version.
ARG BINSTALL_VERSION=1.29.0
ARG DIOXUS_CLI_VERSION=0.7.11
RUN rustup target add wasm32-unknown-unknown && \
    curl -fsSL "https://github.com/cargo-bins/cargo-binstall/releases/download/v${BINSTALL_VERSION}/cargo-binstall-$(uname -m)-unknown-linux-musl.tgz" \
      | tar -xz -C /usr/local/cargo/bin cargo-binstall && \
    cargo binstall --no-confirm --locked "dioxus-cli@${DIOXUS_CLI_VERSION}"

WORKDIR /app
COPY . .

# The server binary and, beside it, the public folder the browser loads: the
# wasm, its loader and the css.
RUN dx bundle --web --release && \
    mv "target/dx/__app__/release/web" /bundle

# Runtime stage: no build tooling, no source.
FROM debian:${DEBIAN_VERSION}-slim

RUN apt-get update -y && \
    apt-get install -y ca-certificates && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY --from=builder /usr/local/bin/sops /usr/local/bin/sops
COPY --from=builder /bundle/server bin/__app__
COPY --from=builder /bundle/public public
COPY bin/server bin/migrate bin/

# The encrypted environment files, which bin/server decrypts on the host.
# Ciphertext only: the private half of the age key never enters the image and
# arrives as SOPS_AGE_KEY at run time.
COPY envs envs

USER nobody

CMD ["/app/bin/server"]
