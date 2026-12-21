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
| Test users | `engineer@lab.local`, `engineer2@lab.local` (role `engineer-readonly`; random passwords that weren't saved, so reset them in Admin → Users) |
| Seeded | workspace `example-vpc` with one completed plan; agent pool `lab-pool` with one listener |
| Apply | `make terrapod-apply` (applies both Argo CD Applications) |
| Upgrade | bump `targetRevision` in `terrapod.yaml` (chart version = release tag without the `v`) |

Layout:
- `terrapod.yaml` — two Argo CD Applications: `terrapod-datastores` and `terrapod` (the OCI chart `oci://ghcr.io/mattrobinsonsre/terrapod` + `values.yaml` + `route/`).
- `datastores/` — Postgres and Redis as plain resources.
- `values.yaml` — based on the chart's `values-eval.yaml`.
- `route/httproute.yaml` — `terrapod.localhost` → `terrapod-web:3000`.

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
