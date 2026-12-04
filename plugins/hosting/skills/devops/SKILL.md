---
name: devops
description: The DevOps tools every project gets, ours included: host an environment, deploy it at a commit, probe what it serves, and back it up or restore prod's backup into it, each by asking the CodeMySpec server, which holds every credential. Read it before setting up or changing dev, uat or prod, on a failed deploy, or to check what an environment serves.
---

# DevOps

Every tool here is a thin script that asks the CodeMySpec server to do the
work. The server holds every provider credential and every box key; the scripts
hold none and print none. Prod deploys are the owner's call: never start one.

## A work's copy

The loop cuts each work a copy of its own with `git worktree add` and runs `just copy-setup` in the work's project there, once. Before the copy is removed it runs `just copy-teardown`. A failing setup stops the work; a failing teardown is logged and the copy is removed all the same.

## After a work lands

The loop merges the work into the main copy and pushes it. Everything after the push is the server's: a push to main deploys dev, CI runs `just ci` on the pushed commit, a green run deploys uat, and prod is deployed only on the owner's word.

## Tools

Paths are from the plugin's root. Each reads `CMS_SERVER_URL` and `CMS_PROJECT_ID` and signs in with `CMS_TOKEN` (a person's OAuth bearer) or, in a CI job, the project's `CMS_DEPLOY_KEY`. Each prints one JSON event a line, the last `pass` or `fail` (a `fail` carries the server's words in `message`), and exits 0 pass, 1 fail, 2 usage.

- `tools/deploy/kamal/apply <environment> [<commit>]`: deploys the environment at the commit (default: this checkout's HEAD) through `POST /api/devops/deploy/apply`, and polls the job until it is done or failed. A pass carries `facts.commit`.
- `tools/deploy/kamal/probe <environment> [<commit>]`: passes only when the environment serves exactly that commit and is healthy (`POST /api/devops/deploy/serves`).
- `tools/host/apply <environment> [<hostname>]`: re-provisions a hosted environment of this project (`POST /api/devops/host`, the server's `HostedDev.host`). A `<hostname>` (e.g. `dev.example.com`) sets the placement's custom hostname; without one it is left as it is. Refused for another project's environment. Never prod.
- `tools/dns/cloudflare/probe <environment> zone=<zone> address=<ip> [host=<name>] [ttl=<seconds>]`: whether `host` (default `<environment>.<zone>`) is one unproxied A record to `address`, with a `record` event for each record there. Reads only.
- `tools/dns/cloudflare/apply <environment> zone=<zone> address=<ip> [host=<name>] [ttl=<seconds>]`: makes it so, with a `changed` event for each write; a second run changes nothing. The DNS tools have no server half: they call Cloudflare themselves with `CLOUDFLARE_API_TOKEN` from their environment (in our actions it comes from the environment's sops file), never print it, and fail naming it when it is missing. They read none of the `CMS_*` settings above.
- `tools/email/resend/probe <environment> zone=<zone> | domain=<name>`: whether the sending domain (default `<environment>.<zone>`) exists in Resend and is verified, with a `record` event for each DNS record Resend asks for. Reads only.
- `tools/email/resend/apply <environment> zone=<zone> | domain=<name> [region=<region>]`: creates the domain in Resend when it is not there and asks Resend to verify it when it is not verified, with a `changed` event for each write; a domain already there is not created again. Like the DNS tools, the email tools have no server half: they call Resend themselves with `RESEND_API_KEY` from their environment (in our actions it comes from the environment's sops file), never print it, and fail naming it when it is missing.
- `tools/storage/hetzner/probe <environment> bucket=<name> [location=<location>]`: whether the bucket is one the environment's keys own and it answers them. Reads only.
- `tools/storage/hetzner/apply <environment> bucket=<name> [location=<location>]`: creates the bucket when it is missing (a `changed` event), and changes nothing when the probe passes; it never makes, rotates or replaces keys (Hetzner issues them only in its console). Like the DNS tools they have no server half: they call Hetzner's object storage themselves with `HETZNER_STORAGE_ACCESS_KEY_ID` and `HETZNER_STORAGE_SECRET_ACCESS_KEY` from their environment (in our actions they come from the environment's sops file), never print them, and fail naming any that is missing.
- `tools/server/hetzner/probe <environment> name=<server> type=<server type> location=<location> [ipv4=<address>]`: whether the environment's box exists in Hetzner Cloud, with a `server` event giving its type, location and IPv4; fails on a missing box or any of them differing from the spec. Reads only.
- `tools/server/hetzner/apply <environment> name=<server> type=<server type> location=<location> [ipv4=<address>] [image=<image>] [ssh_keys=<name,name>]`: creates the box when it is missing (a `changed` event; `ipv4` names the primary IP it takes), and changes nothing when it matches. It never deletes or resizes a box: on a mismatch it reports it and stops. Like the DNS tools the server tools have no server half: they call Hetzner themselves with `HETZNER_API_TOKEN`, from `envs/<environment>.enc.env` through sops (decrypted by the job, or with `sops -d` when it is not set), never print it, and fail naming it when it is missing. Both write a CTRF JSON result to `CTRF_RESULT`, else `.code_my_spec/evidence/<id>.ctrf.json`.
- `tools/secrets/sops/list <environment>`: the keys `envs/<environment>.enc.env` holds, in `facts.keys`, decrypted with the age key in `SOPS_AGE_KEY` (in our actions, the environment's `SOPS_AGE_KEY` GitHub environment secret). Never prints a value.
- `tools/secrets/sops/set <environment> <KEY> <file>`: sets `KEY` in `envs/<environment>.enc.env` to the contents of `<file>` with `sops --set`, with the same `SOPS_AGE_KEY`. Never prints the value. Commit the changed file. Like the DNS tools, the secrets tools have no server half and read none of the `CMS_*` settings.
- `bin/resolve.exs <devops.yml>`: resolves a project's devops.yml, one `<environment>: <concept> <provider> [setting ...]` a line, to `tools/<concept>/<provider>/{apply,probe}`, refusing by name any line with no script before anything runs.
- Backup and restore are GitHub Actions in the app's repo: the plugin's `workflows/backup.yml` (nightly for prod) and `workflows/restore.yml` (prod's newest verified backup onto dev or uat, anonymized by `priv/repo/anonymize.sql`, then migrated; never prod), thin callers of CodeMySpec's reusable workflows. The environments page dispatches them.

Keep no credentials in a recipe, a script or a commit.

## Beside this file

- `cloudflare-dns-tunnels.md`: when adding or changing DNS records, a dev tunnel, or SSL modes.
- `phoenix/deploy-stack.md`: first, for how a Phoenix app's image is built and deployed with Kamal.
- `phoenix/hetzner-docker-deploy.md`: when provisioning a Hetzner server, deploying with Kamal, or fixing the Dockerfile.
- `phoenix/onboarding-existing-kamal-app.md`: before the first deploy of an app that already deploys with Kamal.
- `phoenix/secrets-ssm.md`: when managing local secrets with Varlock or prod and uat secrets in SSM.
- `phoenix/aws-s3-iam.md`: when creating S3 buckets or IAM users, or configuring ExAws.
- `phoenix/s3-cloudflare-image-host.md`: when serving static images from S3 behind Cloudflare.
- `phoenix/url-migration-redirects.md`: when a URL moves and old links must keep working.
- `phoenix/dotenvy.md`: when reading env vars or `.env` files in `config/runtime.exs`.
- `phoenix/cloudflare-resend-email-setup.md`: when setting up transactional email with Resend and Cloudflare DNS.
- `phoenix/resend/README.md`: when sending or receiving email through Resend, for which file in `phoenix/resend/` to read.

## Read next

1. Your other skills, as your brief lists them: one for the project's language, and one for each framework it uses. This file is the loop's rules; they are how the work is done in this project's stack.
2. The project's `.code_my_spec/skills/`, and `.code_my_spec/knowledge/<skill>/` for each skill you read.

Where the project's files and a skill disagree, the project's files win.
