# DevOps Knowledge

Reference docs for infrastructure, deployment, and environment management.

> **Deploy stack:** The project's CI builds its Dockerfile and pushes the image to ghcr as `ghcr.io/<org>/<app>:<sha12>`. A deploy pulls that image onto the app server and deploys it with Kamal 2 + kamal-proxy; nothing is built at deploy time. See `hetzner-docker-deploy.md`.

## When to read what

| Task | Read |
|------|------|
| Provision a Hetzner server or deploy with Kamal | `hetzner-docker-deploy.md` |
| Pull a commit's image from ghcr and deploy it | `hetzner-docker-deploy.md` |
| Dockerfile gotchas (envs touch, assets retry, ARM) | `hetzner-docker-deploy.md` |
| Manage local or SSM-backed secrets | `secrets-ssm.md` |
| Create S3 buckets or IAM users | `aws-s3-iam.md` |
| Configure ExAws credentials | `aws-s3-iam.md` |
| Add or change DNS records; dev tunnel; SSL modes | `../cloudflare-dns-tunnels.md` |
| Serve static images from a CDN | `s3-cloudflare-image-host.md` |
| Migrate URLs without losing SEO link equity | `url-migration-redirects.md` |
| Transactional email (Resend + Cloudflare DNS) | `cloudflare-resend-email-setup.md` |
| Onboard an existing app with Kamal history | `onboarding-existing-kamal-app.md` |

## Deploy flow at a glance

```text
green commit + Dockerfile
  -> CI pushes ghcr.io/<org>/<app>:<sha12>
  -> deploy checks the image is in ghcr, the app server pulls it
  -> migrate -> health check -> Kamal traffic swap
```

A deploy builds nothing: if the commit's image is not in ghcr yet (CI has not run green on it), the deploy stops and says so. `HostedDev.Ghcr` names and checks the image; `HostedDev.deploy_at/3` (hosted environments, through `deploy_app.sh`) and `HostedDev.Kamal` (CodeMySpec's own prod, through `cms-deploy.yml`) own migration, health, and swap ordering.

## Key conventions

- **Image tag = short commit SHA.** `ghcr.io/<org>/<app>:<sha12>`, owner and repository lowercased. CI builds it for the architecture of the app server.
- **Migrate before traffic swap.** Keep migrations additive while the previous container may still be serving.
- **Health is independent.** The proxy's `/health` probe must work without session, auth, or database access and must not redirect.
- **Pull from ghcr.** The app server pulls the image from ghcr with a pull credential. Keep that credential in secrets, never on a command line or in output.
- **Project-specific resources.** Read the environment's server, DNS, and secret resources for actual hostnames and credentials. The SSM/Varlock guides describe apps using that secret layout.
