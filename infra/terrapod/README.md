# Terrapod in the lab

Primer for Terrapod (https://github.com/mattrobinsonsre/terrapod), written against **v2.0.1**, the
version deployed here. Upstream docs live in the repo's `docs/`; the most useful ones are linked at the bottom.

## What it is, in one paragraph

A self-hosted, open-source (MPL-2.0, no paid tier) replacement for Terraform Enterprise / HCP
Terraform that runs on Kubernetes. It stores remote state, runs plans and applies, hosts a
private module/provider registry, and adds RBAC, OPA policy, cost estimation, security scanning,
drift detection and an audit log. It implements the part of the TFE V2 API that the `terraform` /
`tofu` `cloud` backend uses, so moving a workspace over is mostly changing `hostname` and setting
`organization = "default"`. Terraform and OpenTofu come first; Terragrunt, Pulumi and Ansible are
supported too, shaped into the same flow.

## Mental model for someone who knows TFE / HCP Terraform

| TFE / HCP concept | Terrapod |
|---|---|
| Organizations | **Exactly one**, always called `default`. Need hard isolation? Run a second Terrapod install. |
| Projects, Teams | **Don't exist.** Replaced by **labels** on resources and **roles** that match labels. A "team" is a label. |
| Workspace | Same idea: state + variables + runs + settings. The unit everything is scoped to. |
| Execution modes | `local` (CLI runs on your machine, Terrapod stores state) and `agent` (runs on Kubernetes Jobs). TFE's `remote` is **rejected** (422). |
| Agents | **Agent pools** + a **listener** per pool that creates a Kubernetes Job per run phase. |
| Sentinel | **OPA / Rego** only. |
| VCS integration | **GitHub App** or **GitLab token** only. Polled outbound by default; webhooks optional. |
| `hashicorp/tfe` provider, go-tfe automation | **Not a drop-in.** Only the CLI's slice of the API. Use Terrapod's own API (`/api/v1`) or its own Terraform provider. |
| Migration | `terrapod-migrate` (dry-run first): workspaces, vars, state, varsets, VCS connections, run triggers, notifications, pools. RBAC is suggested, never applied. |

## Architecture

```
browser / terraform CLI
        │
        ▼
  terrapod-web (Next.js, :3000)   ← the only entry point; serves the UI and proxies all API calls (BFF)
        │
        ▼
  terrapod-api (FastAPI, :8000)   ← all logic: /api/tfe/v2 (CLI surface), /api/v1 (native API),
        │                            auth, registry, VCS polling, scheduler
        ├── PostgreSQL            ← users, workspaces, runs, state metadata
        ├── Redis                 ← sessions, SSE channels, heartbeats, caches
        └── object storage        ← state files, plans, logs, registry artifacts (S3/Azure/GCS/filesystem)

  terrapod-listener               ← joins an agent pool, holds an OUTBOUND SSE stream to the API,
        │                            creates one Kubernetes Job per run phase
        ▼
  runner Job (terraform/tofu)     ← short-lived, run-scoped token; pulls config/state from the API, uploads results
```

Things people ask about:
- **Nothing connects into the runners.** Listeners dial out to the API, so a pool can live in another cluster or network.
- **VCS is polled over outbound HTTPS.** Webhooks only trigger an immediate poll, so they're optional.
- **Providers, engine binaries, images and packages go through a pull-through cache**, with a sealed mode for air-gapped execution.
- **Cloud credentials:** runners can use workload identity (EKS Pod Identity/IRSA, GKE WIF, Azure WI) instead of static keys, and you can give the plan and apply phases different identities.

## Run lifecycle

```
pending → queued → planning → planned → confirmed → applying → applied
                      │          │                     │
                   errored    discarded             errored        (any non-terminal → canceled)
```
- `auto_apply_mode`: `never` (wait for a human), `always`, or `create` / `create_update` (auto-apply only within a declared "comfort zone").
- Only one apply-capable run per workspace at a time; plan-only (speculative) runs are exempt.
- **Run tasks** can gate at `pre_plan` / `post_plan` / `pre_apply`. **Run triggers** queue downstream workspaces after an apply. **Drift detection** is scheduled plan-only runs.

## VCS workflows (per workspace)

| Mode | On PR push | Apply | Who authorizes |
|---|---|---|---|
| `merge_then_apply` (default, TFE-style) | speculative plan | after merge, on the default branch | Terrapod RBAC |
| `apply_then_merge` (Atlantis-style) | plan you can apply from a PR comment (`terrapod apply`) | before merge, on the PR head | VCS push access, plus Terrapod RBAC if the commenter's account is linked |

A speculative plan still **runs the PR's code** (module sources, providers, `data` sources) with
the workspace's plan credentials. Fork PR plans are off by default (`allow-fork-pr-plans`).

## RBAC (what we tested here)

- **Built-in roles:** `admin` (bypasses everything), `audit` (read everything, including roles, VCS connections and the audit log), `everyone` (implicit; read on workspaces labelled `access: everyone`).
- **Custom roles** match resources by `allow-labels` / `allow-names` / `allow-all`; deny rules always win. The grant is a set of **capabilities** (`run:plan`, `run:apply`, `var:write`, `state:read`, ...). The levels `read` / `plan` / `write` / `admin` are just presets, so "plan but never apply" is an ordinary role.
- **Resolution order:** platform admin → audit → workspace owner (if `owner_grants_admin`) → union of matching custom roles → `everyone` floor → 403.
- **Gap:** any logged-in user can **create a workspace**; there's no permission for it. By default the creator becomes owner and gets admin on it.
- **Our mitigation (in `values.yaml`):** `api.config.rbac.owner_grants_admin: false`. Ownership becomes informational, so a read-only engineer who creates a workspace gets only read on it. Verified in the lab: on their own new workspace, adding a variable, queueing a plan, changing settings and deleting all return 403. Stray empty workspaces still need cleaning up by an admin; an automated cleanup was discussed but not built.
- **Quirk:** the create response's `permissions` block still says "can do everything" even though the server refuses; don't trust that block for this case.
- **VCS connections:** creating and managing them is admin-only. *Naming* one on a workspace (which gives that workspace every repo the credential reaches) needs one of: platform admin, the connection's `owner-email`, a role whose `allow-labels` match the connection's labels, or already owning a workspace on it. `allow-all` does **not** count (checked in the 2.0.1 code). So: keep connections admin-owned and don't aim engineer roles' labels at them.

Lab role: `engineer-readonly` = `workspace-permission: read` + `allow-all: true`. Its effective
capabilities are the `*:read` set plus `state:read-metadata`, so no raw state download.

## This deployment

| | |
|---|---|
| URL | https://terrapod.localhost:8443 (UI and API, through `shared-gateway`; plain http on :8080 also works). TLS from `make lab-tls`; trust the CA once with `make lab-tls-trust` |
| Admin | `admin` / `terrapod` (local auth) |
| Users | `admin` only (bootstrap). Check what a role allows with `scripts/rbac_check.py`, which uses a throwaway user. |
| Seeded | workspace `example-vpc` with one completed plan; agent pool `lab-pool` with one listener |
| Apply | `make terrapod-apply` (applies both Argo CD Applications) |
| Upgrade | bump `targetRevision` in `terrapod.yaml` (chart version = release tag without the `v`) |

Layout:
- `terrapod.yaml` — two Argo CD Applications: `terrapod-datastores` and `terrapod` (the OCI chart `oci://ghcr.io/mattrobinsonsre/terrapod` + `values.yaml` + `route/`).
- `datastores/` — Postgres and Redis as plain resources.
- `values.yaml` — based on the chart's `values-eval.yaml`.
- `route/httproute.yaml` — `terrapod.localhost` → `terrapod-web:3000`.
- `config/` — **Terraform for what lives inside Terrapod** (VCS connection, variable sets, workspaces, roles). The source of truth; see below.
- `scripts/` — stdlib Python/bash API helpers for poking and verification (reference only).

## Rebuilding from scratch

The deployment is GitOps (Argo CD); Terrapod's *contents* are Terraform in `config/`, with state in Terrapod
itself (workspace `terrapod-config`). A wiped lab loses that state along with everything it describes, so a
rebuild is just "apply again":

```sh
make terrapod-apply                         # Argo CD: datastores + chart (bootstrap creates admin + lab-pool)
make lab-tls && make lab-tls-trust          # gateway TLS + trust the lab CA (CA is kept in sensitive/tls)
terraform login terrapod.localhost:8443     # browser login as admin/terrapod; token -> ~/.terraform.d
make terrapod-config                        # provider mirror, then init + apply in config/
```

Prerequisites outside git (all in the gitignored `sensitive/`): `github-app.pem` (the GitHub App key) and
`localstack-auth-token.yaml` (for LocalStack, see below). The non-secret IDs are in `config/terraform.tfvars`.

What `config/` manages vs. not:

| Managed in HCL | Not managed (and why) |
|---|---|
| `terrapod_vcs_connection.github` (`vcs.tf`) | `lab-pool`: the chart's bootstrap creates it with its join token; read with `data "terrapod_agent_pool"` |
| `github-demo`, `localstack-demo`, `cli-demo` (`workspaces.tf`) | `admin` user, `example-vpc`: bootstrap |
| variable set `localstack` + its 4 env vars + attachment (`localstack.tf`) | `terrapod-config`: created by `terraform init` (cloud block) |
| role `engineer-readonly` (`rbac.tf`) | The GitHub App itself (GitHub UI) |

Gotchas:
- **Provider install comes from a local mirror.** `make terrapod-provider-mirror` fetches the provider from the GitHub release and checks SHA256SUMS (plus the GPG signature if `gpg` is installed, against the committed `config/terrapod-provider-signing-key.asc`). It goes to `sensitive/terraform-plugins`, with a CLI config there that `make` points Terraform at. Why not the instance's own registry: its download links use the storage `base_url` (`http://terrapod-api:8000`), which runner Jobs need and your Mac can't resolve. `.terraform.lock.hcl` is committed and pins the hash.
- **The provider does not read `terraform login` credentials** (docs say it does; the 2.0.1 code reads only `token` / `TERRAPOD_TOKEN`). The make targets export `TERRAPOD_TOKEN` from `~/.terraform.d/credentials.tfrc.json`.
- **`private_key` on the VCS connection is write-only and forces replacement**, so `vcs.tf` ignores changes to it. Rotate with `terraform apply -replace=terrapod_vcs_connection.github`.
- **Sensitive variable values can't be read back.** An import plans one in-place update to rewrite the value; after that it stays in sync.
- Bump `TERRAPOD_PROVIDER_VERSION` in the Makefile together with the chart's `targetRevision`.

Adopting hand-made objects: add `import {}` blocks (workspaces by name; varset vars as `varset_id/var_id`; varset
attachments as `varset_id/workspace_id`; roles by name; connections and varsets by id), apply, then delete them.
That's how the objects created on 2026-12-21 were adopted.

Why the datastores are separate: the chart's built-in eval Postgres and Redis are Helm
`pre-install` hooks with no delete policy. Argo CD runs those as PreSync hooks on **every** sync
and by default deletes and recreates them, which would wipe the database on every commit to this
repo. It would also regenerate the random DB password on every render.

Lab caveats:
- Every sync re-runs the bootstrap and migrations hooks. Both are idempotent, but bootstrap takes about 3 minutes, so syncs are slow.
- Credentials are fixed and committed (lab only).
- TLS is a lab CA (`sensitive/tls/`, gitignored). The terraform/tofu CLI on macOS only trusts the keychain, which is why `make lab-tls-trust` exists. Runner pods talk to the API in-cluster (`terrapod-api:8000`), so they don't need this cert.

### CLI-driven workflow

```hcl
terraform {
  cloud {
    hostname     = "terrapod.localhost:8443"
    organization = "default"
    workspaces { name = "cli-demo" }
  }
}
```
Run `terraform login terrapod.localhost:8443`, then `terraform init` and `terraform plan`. The workspace's execution mode decides where the plan runs: `agent` runs it on `lab-pool`, `local` runs it on your machine with Terrapod storing state.

Gotchas (found while testing):
- A workspace created by `terraform init` starts in **`local`** execution mode with no pool. To run in the cluster, set execution mode `agent` and pool `lab-pool` (in the UI, or `PATCH /api/tfe/v2/workspaces/{id}` with `{"execution-mode": "agent", "agent-pool-id": "apool-..."}`).
- The lab's default engine is **OpenTofu** (`execution-backend: tofu`), but the version comes from your CLI. Terraform 1.17.3 → "tofu 1.17.3" → the binary download fails. Set the workspace's `execution-backend` to `terraform` (or use the `tofu` CLI).
- Verified 2026-12-21: `terraform init` and `plan` from macOS against `cli-demo`, running on a runner Job in `lab-pool` (the Checkov scan ran and passed).

## VCS-driven setup (GitHub)

Terrapod polls GitHub every 60s over outbound HTTPS, so the lab needs no inbound access or webhooks.
The App credentials live on a Terrapod **VCS connection**. Workspaces point at a repo through that connection.

**Outside setup (GitHub, once):**
1. Create a GitHub App at https://github.com/settings/apps/new:
   - Homepage URL: `https://terrapod.localhost:8443`
   - Webhook **Active: unchecked**
   - Repository permissions: Contents **read**, Metadata **read**, Commit statuses **read & write**, Pull requests **read & write** (nothing else, for `merge_then_apply`)
   - Installable only on this account
2. Generate a private key and save it as `sensitive/github-app.pem` (gitignored, `chmod 600`). Keep the App ID in `sensitive/gh-terrapod.yaml`.
3. Install the App on **only the repos Terrapod should see**. The installation ID is the number in `github.com/settings/installations/<id>`.

**Inside Terrapod (admin)** — now `config/vcs.tf` + `config/workspaces.tf`; the API calls are kept for reference:
1. `POST /api/v1/vcs-connections` with `provider: github`, `github-app-id`, `github-installation-id`, `github-account-login`, `github-account-type: User`, `private-key` (the PEM contents). Leave `owner-email` and `labels` empty so only admins can attach workspaces to it.
2. `POST /api/tfe/v2/organizations/default/workspaces` with `execution-mode: agent`, `execution-backend: terraform`, `auto-apply-mode: never`, `vcs-workflow: merge_then_apply`, `vcs-connection-id`, `vcs-repo-url`, `vcs-branch`, `working-directory`.
3. `PATCH /api/tfe/v2/workspaces/{id}` with `agent-pool-id` and `terraform-version`. The create call doesn't take these.

Within about 60s the poller queues a plan for the branch head.

| Lab value | |
|---|---|
| App ID / installation ID | `6335156` / `195831829` (`smarman85`) |
| VCS connection | `github-smarman85` (`vcs-01a29ae7-ae50-758c-8049-c23c4831c0dd`) |
| Agent pool | `lab-pool` (`apool-01a299f3-b145-73ab-8cfb-74d181c265fb`) |
| Demo repo | `smarman85/terrapod-lab-demo` (clone at `../terrapod-lab-demo`) |
| Workspaces | `github-demo` (repo root), `localstack-demo` (`localstack/`) |

How it behaves:
- A PR gets a speculative plan plus a commit status named **`terrapod/<workspace>`**. GitHub shows it in the PR's checks box; on `main` it's only the small ✓ next to the commit.
- A merge to `main` gets a real plan, which you confirm in the UI.
- Status links point at `terrapod.localhost`, so they only open on your machine.
- A workspace with `working-directory: ""` watches the whole repo, so it also plans (no changes) on commits to subdirectories. Set `trigger-prefixes` to narrow it.
- Creating a workspace queues a plan of the *current* head straight away. If its directory isn't pushed yet, that first run errors harmlessly.

Credentials: the App key is the only secret. It sits in the lab Postgres **unencrypted** (encryption at rest is off here). Runners never get a GitHub credential; the API fetches the code and hands it to them. To revoke, delete the key in the App settings or uninstall the App.

## LocalStack as an AWS target

The Terraform stays ordinary AWS code (an empty `provider "aws" {}`). A Terrapod **variable set** supplies the endpoint and dummy credentials as environment variables. The same code would run against real AWS on a pool with an IAM role and no variable set.

```
localstack/main.tf ──► workspace localstack-demo ◄── variable set "localstack" (AWS_* env)
                              │
                       runner Job (lab-pool) ──► localstack.localstack.svc.cluster.local:4566
```

**Outside setup:**
1. LocalStack Pro exits at startup without a license. Put your token in `sensitive/localstack-auth-token.yaml` (copy `infra/localstack/auth-token-secret.example.yaml`), then run `make localstack-apply`.
2. Check it: `curl -s http://localstack.localhost:8080/_localstack/health`.
3. Optionally, add an AWS CLI profile for checking resources from your Mac. In `~/.aws/config`:
   ```ini
   [profile localstack]
   region = us-east-1
   endpoint_url = http://localstack.localhost:8080
   ```
   And in `~/.aws/credentials`, `[localstack]` with `aws_access_key_id = test` and `aws_secret_access_key = test`.

There's no NetworkPolicy in `terrapod` or `localstack`, so runners can reach the service directly. If you turn on the chart's `networkPolicies`, runner egress to port 4566 must be allowed.

**Inside Terrapod (admin)** — now `config/localstack.tf`; the API calls are kept for reference:
1. `POST /api/tfe/v2/organizations/default/varsets` creates `localstack` (not global, not priority).
2. `POST /api/tfe/v2/varsets/{id}/relationships/vars` adds four `category: env` variables:

   | Key | Value |
   |---|---|
   | `AWS_ENDPOINT_URL` | `http://localstack.localstack.svc.cluster.local:4566` |
   | `AWS_REGION` | `us-east-1` |
   | `AWS_ACCESS_KEY_ID` | `test` |
   | `AWS_SECRET_ACCESS_KEY` | `test` (marked sensitive, so it can't be read back) |

3. Create the workspace as in the VCS section, with `working-directory: localstack`.
4. `POST /api/tfe/v2/varsets/{id}/relationships/workspaces` with `[{"type": "workspaces", "id": "<ws id>"}]` attaches the set to that workspace only.

In the UI, variable sets are under **Admin → Variable Sets** (`/admin/variable-sets`), visible to admins only. A workspace only lists the sets attached to it.

| Lab value | |
|---|---|
| Variable set | `localstack` (`varset-01a29b07-57a0-7c8d-aa0b-93030c63cce0`) |
| Workspace | `localstack-demo` (`ws-01a29b0d-5008-7eb4-a691-2d910422d51e`) |
| Resources | SQS `terrapod-demo`, SSM `/terrapod-demo/greeting` (account `000000000000`) |

Check the result: `aws sqs list-queues --profile localstack` and `aws ssm get-parameter --name /terrapod-demo/greeting --profile localstack`.

Notes:
- The first plan takes about a minute longer while Terrapod's provider cache fetches `hashicorp/aws` (v6.75.0 at the time). Later runs use the cache.
- With `test`/`test` the provider's STS credential check only passes when the endpoint really is LocalStack, so a successful plan already proves the routing.
- S3 isn't wired up yet. At this endpoint LocalStack needs path-style addressing; untested whether an env var is enough or the code needs `s3_use_path_style = true`.
- Verified 2026-12-21: push → plan → confirm → apply; the queue and parameter showed up in LocalStack.

## Poking at it

```sh
# discovery document (what terraform reads)
curl -s https://terrapod.localhost:8443/.well-known/terraform.json

# pods / hook jobs
kubectl -n terrapod get pods,jobs
kubectl -n argocd get applications terrapod terrapod-datastores
```

API basics:
- **Native API:** `/api/v1/...` (roles, role-assignments, users, workspaces, agent-pools, ...).
- **CLI surface:** `/api/tfe/v2/...` (`organizations/default/workspaces`, `runs`, `vars`, ...).
- **Programmatic login:** `POST /api/v1/auth/local/authorize` (email, password, S256 PKCE challenge) returns a code. `POST /api/v1/auth/token` (form: `grant_type=authorization_code`, `code`, `code_verifier`) returns a `session_token`. Send it as `Authorization: Bearer <token>`.
- **Long-lived tokens:** `POST /api/v1/users/{user_id}/authentication-tokens`.

## Quick answers

- **Does it work with OpenTofu?** Yes; engine and version are chosen per workspace (lab default engine is `tofu`).
- **Plan but not apply?** Yes, give a role `run:plan` without `run:apply`.
- **Read-only engineers?** Yes, a read role. They can still create (empty) workspaces; see RBAC above.
- **Teams or projects?** No; use labels.
- **Multiple orgs?** No; one `default` org. Use separate installs for hard isolation.
- **Production datastores?** External PostgreSQL 14+ and Redis 7+. The in-cluster ones are eval/dev only.
- **Kubernetes required?** Yes (the Helm chart is the only install path; runners are Kubernetes Jobs).
- **Bitbucket or Azure DevOps?** Not as VCS connections; those repos can still use CLI-driven workspaces.
- **Sentinel?** No; OPA/Rego. The migration tool lists Sentinel policies for you to rewrite.
- **Getting off it?** State is plain Terraform state in your own bucket (`state/{workspace_id}/{version_id}.tfstate`), with a documented break-glass recovery.
- **Maturity:** 1.0 in March 2026, 2.0 in December 2026; SemVer contract enforced in CI; 1.11.x supported until at least 2027-03-17. Small core team, weekly releases. Terrakube is the more mature alternative and has multi-org.

## Upstream docs worth reading (in `docs/` of the repo)

`getting-started.md`, `architecture.md`, `rbac.md` + `rbac-capabilities.md`, `runners.md`,
`vcs-integration.md` + `vcs-workflows.md`, `cloud-credentials.md` + `cloud-identity.md`,
`known-limitations.md`, `faq.md`, `tfe-cli-surface.md`, `migration.md`, `deployment.md`,
`security-hardening.md`, `alternatives.md`.
