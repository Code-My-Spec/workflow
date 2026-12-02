# Hetzner + Kamal Deployment

Reference for provisioning Hetzner Cloud servers and deploying a Phoenix/Elixir app with **Kamal 2**. The project's CI builds its Dockerfile for every green commit and pushes the image to ghcr as `ghcr.io/<org>/<app>:<sha12>`. A deploy pulls that image onto the app server; nothing is built at deploy time. Kamal runs the image and **kamal-proxy** terminates TLS and routes by hostname.

**Stack:** Hetzner ARM64 or x86 servers, Ubuntu 24.04, Kamal 2 + kamal-proxy, images in ghcr, and the project's runtime secret mechanism. The provisioning code is the authority for server sizes, networking, registry credentials, and deploy commands.

Companion playbooks:
- `secrets-ssm.md` — SSM and Varlock guidance for apps that use that secret layout.
- `aws-s3-iam.md` — S3 and SSM IAM guidance for those apps.

> **History:** Some existing apps used Docker Compose, a separate reverse proxy and rsync. Those examples do not describe the current CodeMySpec provisioning path.

## Provisioning and networking

The provisioning server step creates or finds the app server. The server keeps no registry of its own: it pulls each image from ghcr. Kamal's `retain_containers` keeps the running release and one stopped release for rollback.

CI must build the image for the architecture Hetzner reports for the target app server; do not assume a requested server type was actually provisioned. A single-architecture image for the target host is sufficient.

Open SSH and the ports needed by kamal-proxy on the app server. For project-specific hostnames, IPs, and credentials, consult the environment's provisioning resources rather than copying values from another app.

## Image and deploy flow

The Dockerfile is CI's build input. Nothing is built when the project is created or when it deploys. The deploy reads the commit to deploy, uses its first 12 characters as the image tag, and names the image `ghcr.io/<org>/<app>:<sha12>` (owner and repository lowercased). It then asks ghcr whether that tag exists; if CI has not pushed it, the deploy stops with that reason rather than building anything.

The deploy passes `CMS_IMAGE`, the app host, the registry credential, the SSH key and the secret key to the deploy script (`deploy_app.sh` for hosted environments, `cms-deploy.yml` for CodeMySpec's own prod); credentials never go on a command line or into output. The app server pulls the image from ghcr; the script never builds. The deployment migrates against the new image before moving traffic, then checks health and swaps traffic. On a failed migration, health check, or swap, the previous version remains live. The first deploy has a separate bootstrap path because Kamal's host env file does not yet exist.

```text
green commit + Dockerfile
  -> CI pushes ghcr.io/<org>/<app>:<sha12>
  -> deploy checks the image is in ghcr, the app server pulls it
  -> migrate -> health check -> Kamal traffic swap
```

A deploy never builds an image and never waits on a workflow run: the image is in ghcr or the deploy does not start. See `lib/code_my_spec/devops/hosted_dev/ghcr.ex`, `hosted_dev.ex` and `hosted_dev/kamal.ex` for the executable contract.

## Dockerfile gotchas for Phoenix builds

These details apply to the Dockerfile CI builds before pushing to ghcr:

1. **Create empty `envs/` placeholders** when Dotenvy or Varlock loaders require files during the image build, while production secrets arrive at runtime:

   ```dockerfile
   RUN mkdir -p envs && touch envs/.env envs/prod.env
   ```

2. **Retry `mix assets.deploy`** if esbuild or tailwind binary downloads intermittently fail, especially on ARM:

   ```dockerfile
   RUN for attempt in 1 2 3 4 5; do \
         mix assets.deploy && break; \
         [ "$attempt" = "5" ] && exit 1; \
         sleep $((attempt * 5)); \
       done
   ```

3. **Install Node only when needed.** If the app bundles an npm package through esbuild (for example `html-to-image`), install `nodejs npm` in the builder stage and run `npm install` in `assets/` before `mix assets.deploy`. The managed esbuild binary alone does not require this.

4. **Handle ARM for bundled non-Elixir binaries.** Match the target host architecture when downloading a CLI in the Dockerfile. Docker's `TARGETARCH` can select the right artifact:

   ```dockerfile
   ARG TARGETARCH
   RUN case "${TARGETARCH:-amd64}" in \
         amd64) ARCH=64-bit ;; \
         arm64) ARCH=arm64 ;; \
       esac && curl -sSL ".../tool_${ARCH}.tar.gz" | tar xz ...
   ```

## Health and migrations

The proxy's health path must answer without session, auth, CSRF, or database access. Put `/health` outside router pipelines and exclude it from `force_ssl`; otherwise the proxy's plain-HTTP probe may receive a redirect rather than a successful response. Migrations must be additive while the old container still serves traffic against the new schema.

## References

- [Kamal docs](https://kamal-deploy.org/)
- [kamal-proxy](https://github.com/basecamp/kamal-proxy)
- [Phoenix releases guide](https://hexdocs.pm/phoenix/releases.html)
