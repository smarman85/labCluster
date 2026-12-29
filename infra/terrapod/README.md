# Terrapod in the lab

[Terrapod](https://github.com/mattrobinsonsre/terrapod) **v2.0.1** is a self-hosted Terraform
Enterprise replacement. This directory deploys it into the lab, wires it to the in-cluster
LocalStack, and gives you two ways to run Terraform through it: from your terminal (CLI-driven)
and from pull requests on your fork (VCS-driven).

The goal is familiarity with the tool and the workflow, set up the way production would be where
that's cheap: GitOps for the install, Terraform for Terrapod's own configuration, credentials
injected by the platform rather than written into code. Where production pieces would be heavy to
run in a lab (SSO, managed databases, cloud storage), the lab uses a simple stand-in;
[Lab vs production](#lab-vs-production) lists each one.

## Start here

You need the base lab from [ONBOARDING.md](../../ONBOARDING.md) (k3d + Istio + Argo CD, synced from
**your fork**), plus `terraform` (1.6+), `python3`, `openssl` and the `aws` CLI. `gpg`
(`brew install gnupg`) is optional; with it, provider downloads are signature-checked too.

| Step | Command | Notes |
|---|---|---|
| 1. LocalStack | copy `infra/localstack/auth-token-secret.example.yaml` to `sensitive/localstack-auth-token.yaml`, add your token, then `make localstack-apply` | The LocalStack image needs an auth token (from your account at app.localstack.cloud; check which plan your team uses). |
| 1b. Floci (alternative) | `make floci-start` | Another AWS emulator. No token needed, so you can use it instead of LocalStack, or run both. See [Floci instead of LocalStack](#floci-instead-of-localstack). |
| 2. TLS | `make lab-tls-trust` | The base install already created a lab CA and the gateway's HTTPS certificate (`make lab-tls`, in `sensitive/tls/`). The `terraform` CLI requires HTTPS and on macOS only trusts the keychain, so trusting the CA asks for your password. A new CA (e.g. `sensitive/tls/` deleted) needs trusting again. |
| 3. Terrapod | `make terrapod-up` | Installs Terrapod via Argo CD (from your fork), waits for it, creates a lab API token, and applies `config/` (review the plan, type `yes`). |
| 4. CLI path | [Try it: CLI-driven](#try-it-cli-driven) | No GitHub needed. |
| 5. GitHub path (optional) | [Try it: VCS-driven](#try-it-vcs-driven-optional) | Needs a GitHub App on your fork. |

The UI is at https://terrapod.localhost:8443 (`admin` / `terrapod`). LocalStack is at
http://localstack.localhost:8080.

```mermaid
flowchart TD
    A["Base lab: ONBOARDING.md<br/>k3d + Istio + Argo CD, from your fork"] --> B
    B["sensitive/localstack-auth-token.yaml<br/>make localstack-apply"] --> C
    C["make lab-tls-trust<br/>(password prompt; CA made by the base install)"] --> D
    subgraph up["make terrapod-up"]
      D["terrapod-apply<br/>Argo CD: datastores + chart"] --> E["terrapod-wait<br/>both apps Healthy"]
      E --> F["terrapod-token<br/>sensitive/terrapod-token"]
      F --> G["terrapod-provider-mirror<br/>sensitive/terraform-plugins"]
      G --> H["terrapod-config<br/>terraform apply in config/"]
    end
    H --> I["CLI path<br/>demo/localstack-cli"]
    H -.->|"optional: GitHub App +<br/>sensitive/terrapod.tfvars,<br/>re-run make terrapod-config"| J["VCS path<br/>demo/basic, demo/localstack"]
```

### Try it: CLI-driven

Terraform runs from your terminal; the plan and apply execute on a runner Job in the cluster
(workspace `localstack-cli`, agent mode), which gets the LocalStack endpoint from the `localstack`
variable set.

```sh
cd infra/terrapod/demo/localstack-cli
export TF_CLI_CONFIG_FILE="$(git rev-parse --show-toplevel)/sensitive/terraform-plugins/terraform.rc"
terraform init
terraform plan                 # streams from the runner; also visible in the UI
terraform apply                # confirm in the terminal (or in the UI)

aws --profile localstack sqs list-queues     # profile: see "LocalStack" below
terraform destroy
```

What you'll see:
- **`terraform plan` is speculative** (plan-only) and can never be applied. `terraform apply` starts a new run, plans again, and your `yes` confirms it in Terrapod (the same as **Confirm & apply** in the UI).
- **`Saved the plan to: /workspace/src/tfplan`** is a path inside the runner pod, so ignore the "run terraform apply" hint after it.
- **The timestamped `[info]` lines** (`plan completed`, `plan-artifacts tar built`) come from Terrapod's runner wrapper, not Terraform. The plan text may appear twice around them.
- **`kubectl -n terrapod get jobs,pods -w`** in another terminal shows separate `tprun-…-plan` and `tprun-…-apply` Jobs.
- **The queue URL looks like `http://sqs.us-east-1.localhost.localstack.cloud:4566/000000000000/terrapod-cli-demo`.** That's LocalStack's URL format; account `000000000000` is what the `test` keys map to.

`TF_CLI_CONFIG_FILE` is the CLI config `make terrapod-up` writes: it holds the lab token, so
there's no `terraform login`. If your `terraform` isn't 1.17.3, set `terraform_version` in
`sensitive/terrapod.tfvars` to match it and re-run `make terrapod-config`.

```mermaid
sequenceDiagram
    actor You
    participant CLI as terraform CLI (your Mac)
    participant TP as Terrapod API
    participant Job as runner Job (lab-pool)
    participant LS as LocalStack
    You->>CLI: terraform plan
    CLI->>TP: upload config, queue run (workspace localstack-cli)
    TP->>Job: listener starts a Job with the variable set's AWS_* env
    Job->>LS: provider calls (STS, SQS, SSM)
    Job-->>TP: plan + logs
    TP-->>CLI: streamed output
    You->>CLI: terraform apply, yes
    TP->>Job: apply Job
    Job->>LS: create queue + parameter
    Job-->>TP: new state version
```

### Floci instead of LocalStack

The same demos exist for Floci, wired up the same way: workspaces labelled `target = floci` get the
`floci` variable set (`config/floci.tf`).

| | LocalStack | Floci |
|---|---|---|
| CLI-driven | `demo/localstack-cli` | `demo/floci-cli` |
| VCS-driven | `demo/localstack` (`localstack-vcs`) | `demo/floci` (`floci-vcs`) |
| License token | Required | None |
| Lambda | Runs as pods in the cluster | Doesn't work here (needs Docker) |

Floci keeps everything in memory. After its pod restarts, the next plan wants to create everything
again, because Terrapod's state still lists resources that Floci has forgotten.

### Try it: VCS-driven (optional)

Terrapod polls **your fork** every 15s (the lab has no webhooks; GitHub can't reach it) and runs
`merge_then_apply`: a PR gets a speculative plan, a PR comment and commit statuses; a merge to
`main` gets a real plan that you confirm in the UI. Two workspaces, each watching only its own directory:

| Workspace | Directory | What it does |
|---|---|---|
| `basic-demo` | `infra/terrapod/demo/basic` | `terraform_data` only: no cloud, no credentials |
| `localstack-vcs` | `infra/terrapod/demo/localstack` | SQS queue + SSM parameter in LocalStack |

Setup, once:
1. Create a GitHub App at https://github.com/settings/apps/new:
   - Homepage URL: `https://terrapod.localhost:8443`
   - Webhook **Active: unchecked**
   - Repository permissions: Contents **read**, Metadata **read**, Commit statuses **read & write**, Pull requests **read & write**. Nothing else.
   - Installable only on this account
2. Generate a private key and save it as `sensitive/github-app.pem` (`chmod 600`).
3. Install the App on **your labCluster fork only**. The installation ID is the number at the end of `github.com/settings/installations/<id>`.
4. Copy `config/terraform.tfvars.example` to `sensitive/terrapod.tfvars` and fill in the `github` block.
5. Run `make terrapod-config`. The plan adds the VCS connection and the two workspaces.
6. Check what GitHub thinks the App can see: `infra/terrapod/scripts/github_app_check.sh <installation-id>`.

Then, from your fork's root:

```sh
git switch -c try-terrapod-pr
sed -i '' 's/hello from a VCS-driven run/hello from my first PR/' infra/terrapod/demo/localstack/main.tf
git commit -am "localstack-vcs: change greeting" && git push -u origin try-terrapod-pr
gh pr create --fill            # or open it in the GitHub UI
```

Open the PR **into your fork's `main`**. PRs into the upstream repo are fork PRs, which Terrapod
doesn't plan. Leave `localstack-vcs`'s first run (from when the workspace was created)
unconfirmed, so you can watch the merge replace it.

```mermaid
sequenceDiagram
    actor Dev as You
    participant GH as GitHub (your fork)
    participant TP as Terrapod
    participant Job as runner Job
    participant LS as LocalStack
    Dev->>GH: open PR touching demo/localstack
    TP->>GH: poll (every 15s)
    TP->>Job: speculative plan (localstack-vcs)
    Job->>LS: read only
    TP->>GH: PR comment + statuses terrapod/plan, terrapod/policy
    Dev->>GH: merge to main
    TP->>GH: poll
    TP->>Job: plan on main, run waits in "planned"
    Dev->>TP: Confirm & apply (UI)
    TP->>Job: apply
    Job->>LS: update parameter
    TP->>GH: status "Apply complete"
```

What you'll see on the PR: a comment from Terrapod with a table of affected workspaces (plan
summary, cost Δ, "will apply on merge"), plus aggregate statuses `terrapod/plan` (did every
affected workspace plan?) and `terrapod/policy` (did the gates pass?), pinned to the PR head
commit. Push again and the old plan is cancelled and replaced.

The workspace's run list afterwards (first run at the bottom):

| Run | Status | What happened |
|---|---|---|
| merge to `main` | **Applied** (plan + apply) | The real plan, which you confirmed. The only run that changed anything. |
| your PR | **Planned** (plan only) | The speculative plan. "Planned" is final: plan-only runs never apply and are never superseded. |
| workspace creation | **Discarded** (plan + apply) | The first plan of `main`, never confirmed. Superseded by the merge's run, so the outdated plan can never be applied. |

All three say `vcs-poller`: polling found them, no webhooks involved. `basic-demo` doesn't react
at all, because the PR didn't touch its directory.

Things that surprise people:
- **A plan compares the code with the workspace's *current state*, not with a pending run.** If the first run was never confirmed, the state is empty, so the PR plans `+2` (create both), not "1 to change".
- **`Cost Δ` uses AWS's public prices** with default usage assumptions, so LocalStack resources get a real-looking estimate even though nothing is billed.
- **A plan is refused if state changed after it was made** (another apply, a `state push`).
- Engineers with `engineer-readonly` see everything except `terrapod-config`, and can't start or confirm runs.

## How it fits together

```mermaid
flowchart LR
    subgraph mac["Your Mac"]
      ui["browser"]
      cli["terraform / aws CLI"]
    end
    subgraph k3d["k3d-lab"]
      gw["shared-gateway<br/>:8080 HTTP, :8443 HTTPS"]
      subgraph tpns["ns terrapod"]
        web["terrapod-web"] --> api["terrapod-api"]
        api --- pg[("postgres")]
        api --- rd[("redis")]
        api --- st[("storage PVC<br/>state, plans, logs")]
        lis["listener (lab-pool)"] -->|"outbound SSE"| api
        lis --> job["runner Job"]
      end
      subgraph lsns["ns localstack"]
        ls["localstack :4566"]
      end
      argo["Argo CD"] -.->|syncs| tpns
      argo -.->|syncs| lsns
    end
    gh["GitHub: your fork<br/>(GitHub App)"]
    ui --> gw
    cli --> gw
    gw --> web
    gw --> ls
    job -->|"AWS_ENDPOINT_URL<br/>(variable set)"| ls
    api -->|"polls (outbound)"| gh
```

- **Install (GitOps):** `terrapod.yaml` holds two Argo CD Applications, `terrapod-datastores` and `terrapod` (the OCI chart `oci://ghcr.io/mattrobinsonsre/terrapod` + `values.yaml` + `route/`).
- **Contents (Terraform):** `config/` manages what lives *inside* Terrapod, with state in Terrapod itself (workspace `terrapod-config`).
- **Credentials by label:** the `localstack` variable set reaches every workspace labelled `target = localstack`. A new LocalStack workspace only needs the label. Only an admin can add a label that pulls in a set with a sensitive value.

## Lab vs production

| Area | Lab | Production equivalent |
|---|---|---|
| Install | Argo CD + OCI chart | Same |
| Terrapod's configuration | `config/` (Terraform), applied from your Mac | Same HCL, applied from a pipeline or its own Terrapod workspace |
| Postgres / Redis | Plain in-cluster Deployments (`datastores/`) | Managed services (RDS / Azure Database, ElastiCache / Azure Cache) |
| Object storage | Filesystem PVC | S3 / Azure Blob, reached through workload identity |
| TLS | Lab CA (`make lab-tls`) | Real certificate (cert-manager, ACM, ...) |
| Sign-in | Local `admin` + an API token | OIDC / SAML SSO, IdP groups mapped to roles |
| GitHub | GitHub App, polling every 15s | GitHub App, webhooks + polling |
| Runners | One pool, listener next to the API | A separate runner namespace or cluster per account / environment |
| Cloud credentials | Variable set with LocalStack's dummy keys | IRSA / EKS Pod Identity / Azure WI on the runner ServiceAccount; optionally a read-only plan role and a write apply role |
| Encryption at rest, backups | Off | On (KMS; backup CronJob + database snapshots) |
| NetworkPolicies | Off | On |

## What's here

| Path | What it is |
|---|---|
| `terrapod.yaml`, `values.yaml`, `datastores/`, `route/` | The deployment (Argo CD) |
| `config/` | Terraform for Terrapod's contents. **The source of truth.** |
| `demo/` | `basic/` and `localstack/` (VCS-driven), `localstack-cli/` (CLI-driven) |
| `scripts/` | stdlib API helpers for poking and verification (reference only; [scripts/README.md](scripts/README.md)) |

What `config/` manages, and what it doesn't:

| Managed in HCL | Not managed (why) |
|---|---|
| `localstack-cli` workspace | `lab-pool`: the chart's bootstrap creates it with its join token; `config/` reads it |
| variable set `localstack`, its 4 env vars, its label rule | `admin` user: bootstrap |
| role `engineer-readonly` | `terrapod-config`: created by `terraform init` (cloud block) |
| *with `github` set:* VCS connection, `basic-demo`, `localstack-vcs` | The GitHub App itself (GitHub UI) |

Per-person values live in `sensitive/terrapod.tfvars` (template: `config/terraform.tfvars.example`).
The repo URL is your fork, from the `origin` remote. Everything secret is in the gitignored
`sensitive/`: `github-app.pem`, `localstack-auth-token.yaml`, `terrapod-token`, `terrapod.tfvars`,
`tls/`, `terraform-plugins/`.

### Rebuilding from scratch

A wiped lab loses `terrapod-config`'s state along with everything it describes, so a rebuild is
`make terrapod-up` again; the token is re-minted automatically. One step stays manual: if
`sensitive/tls/` was deleted too, run `make lab-tls-trust` again for the new CA.

### Gotchas

- **The terrapod provider comes from a local mirror.** `make terrapod-provider-mirror` downloads it from the GitHub release and checks SHA256SUMS (plus the signature against `config/terrapod-provider-signing-key.asc` when `gpg` is installed). The instance's own registry doesn't work from your Mac in the lab: its download links use the storage `base_url` (`http://terrapod-api:8000`), which runner Jobs need and your Mac can't resolve. `config/.terraform.lock.hcl` pins the hash. Bump `TERRAPOD_PROVIDER_VERSION` in the Makefile with the chart's `targetRevision`.
- **The provider ignores `terraform login`.** The 2.0.1 code only reads `token` / `TERRAPOD_TOKEN`, whatever its docs say. The make targets export `TERRAPOD_TOKEN` from `sensitive/terrapod-token`.
- **The VCS connection's `private_key` is write-only and forces replacement**, so `config/vcs.tf` ignores changes to it. Rotate with `terraform apply -replace='terrapod_vcs_connection.github[0]'`.
- **Sensitive variable values can't be read back.** An import plans one in-place update to rewrite the value.
- **Adopting hand-made objects:** add `import {}` blocks (workspaces by name; varset vars as `varset_id/var_id`; roles by name; connections and varsets by id), apply, delete them.
- **A new VCS workspace plans the current head straight away.** If its directory isn't pushed yet, that first run errors harmlessly.
- **`trigger_prefixes` only adds directories.** A workspace at the repo root plans on every commit, which is why each demo has its own directory.
- **Statuses and links:** Details links point at `terrapod.localhost`, so they only open on your machine. A PR gets aggregate statuses (`terrapod/plan`, `terrapod/policy`) and a comment; a commit on `main` gets a per-workspace status (`terrapod/<workspace>`), shown only as the small ✓ next to the commit.
- **Runs stuck in `plan_queued` after the lab was off for a while?** The listener lost its identity: its certificate expired, and its single-use join token is spent. You'll see "Certificate expired" and "Invalid or expired join token" in `kubectl -n terrapod logs deploy/terrapod-listener`. Run `make terrapod-listener-rejoin`: it issues a fresh token, stores it in `terrapod-listener-join` (created by `make`, not the chart, so Argo CD doesn't revert it), resets the identity and restarts the listener. Certificates last 7 days in the lab (`agent_pools.listener_cert_ttl_seconds`) and renew at half that, so this only happens after ~3.5 days off.
- **Argo CD syncs are slow** (about 3 minutes) because the bootstrap hook re-runs every sync. It's idempotent.
- **Why the datastores are separate:** the chart's eval Postgres/Redis are Helm `pre-install` hooks without a delete policy. Argo CD would delete and recreate them, PVC included, on every sync, and regenerate the random DB password every render.
- **Credentials here are fixed and committed** (admin password, join token, Postgres password). Lab only. The GitHub App key is stored unencrypted in the lab Postgres (encryption at rest is off). Runners never get a GitHub credential; the API fetches the code and hands it to them.

## LocalStack

LocalStack runs in `ns localstack` (`infra/localstack/`). Runners reach it at
`http://localstack.localstack.svc.cluster.local:4566`; your Mac reaches it at
`http://localstack.localhost:8080`. Neither namespace has a NetworkPolicy. If you turn on the
chart's `networkPolicies`, allow runner egress to port 4566.

The `localstack` variable set (`config/localstack.tf`), on every workspace labelled `target = localstack`:

| Key | Value |
|---|---|
| `AWS_ENDPOINT_URL` | `http://localstack.localstack.svc.cluster.local:4566` |
| `AWS_REGION` | `us-east-1` |
| `AWS_ACCESS_KEY_ID` | `test` |
| `AWS_SECRET_ACCESS_KEY` | `test` (sensitive, so it can't be read back) |

In the UI: **Admin → Variable Sets** (`/admin/variable-sets`), admins only.

An AWS CLI profile for checking from your Mac. In `~/.aws/config`:
```ini
[profile localstack]
region = us-east-1
endpoint_url = http://localstack.localhost:8080
```
And in `~/.aws/credentials`, a `[localstack]` section with `aws_access_key_id = test` and
`aws_secret_access_key = test`.

Notes:
- The first plan in a workspace takes about a minute longer while Terrapod's provider cache fetches `hashicorp/aws`. Later runs use the cache.
- With `test`/`test`, the provider's STS credential check only passes when the endpoint really is LocalStack, so a successful plan already proves the routing.
- S3 isn't in the demos yet: at this endpoint LocalStack needs path-style addressing. Untested whether an env var is enough or the code needs `s3_use_path_style = true`.

## Terrapod primer

### What it is, in one paragraph

A self-hosted, open-source (MPL-2.0, no paid tier) replacement for Terraform Enterprise / HCP
Terraform that runs on Kubernetes. It stores remote state, runs plans and applies, hosts a
private module/provider registry, and adds RBAC, OPA policy, cost estimation, security scanning,
drift detection and an audit log. It implements the part of the TFE V2 API that the `terraform` /
`tofu` `cloud` backend uses, so moving a workspace over is mostly changing `hostname` and setting
`organization = "default"`. Terraform and OpenTofu come first; Terragrunt, Pulumi and Ansible are
supported too, shaped into the same flow.

### Mental model for someone who knows TFE / HCP Terraform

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

### Terrapod's components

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

### Run lifecycle

```
pending → queued → planning → planned → confirmed → applying → applied
                      │          │                     │
                   errored    discarded             errored        (any non-terminal → canceled)
```
- `auto_apply_mode`: `never` (wait for a human), `always`, or `create` / `create_update` (auto-apply only within a declared "comfort zone").
- Only one apply-capable run per workspace at a time; plan-only (speculative) runs are exempt.
- **Run tasks** can gate at `pre_plan` / `post_plan` / `pre_apply`. **Run triggers** queue downstream workspaces after an apply. **Drift detection** is scheduled plan-only runs.

### VCS workflows (per workspace)

| Mode | On PR push | Apply | Who authorizes |
|---|---|---|---|
| `merge_then_apply` (default, TFE-style) | speculative plan | after merge, on the default branch | Terrapod RBAC |
| `apply_then_merge` (Atlantis-style) | plan you can apply from a PR comment (`terrapod apply`) | before merge, on the PR head | VCS push access, plus Terrapod RBAC if the commenter's account is linked |

A speculative plan still **runs the PR's code** (module sources, providers, `data` sources) with
the workspace's plan credentials. Fork PR plans are off by default (`allow-fork-pr-plans`).

### RBAC (what we tested here)

- **Built-in roles:** `admin` (bypasses everything), `audit` (read everything, including roles, VCS connections and the audit log), `everyone` (implicit; read on workspaces labelled `access: everyone`).
- **Custom roles** match resources by `allow-labels` / `allow-names` / `allow-all`; deny rules always win. The grant is a set of **capabilities** (`run:plan`, `run:apply`, `var:write`, `state:read`, ...). The levels `read` / `plan` / `write` / `admin` are just presets, so "plan but never apply" is an ordinary role.
- **Resolution order:** platform admin → audit → workspace owner (if `owner_grants_admin`) → union of matching custom roles → `everyone` floor → 403.
- **Gap:** any logged-in user can **create a workspace**; there's no permission for it. By default the creator becomes owner and gets admin on it.
- **Our mitigation (in `values.yaml`):** `api.config.rbac.owner_grants_admin: false`. Ownership becomes informational, so a read-only engineer who creates a workspace gets only read on it. Verified in the lab: on their own new workspace, adding a variable, queueing a plan, changing settings and deleting all return 403. Stray empty workspaces still need cleaning up by an admin; an automated cleanup was discussed but not built.
- **Quirk:** the create response's `permissions` block still says "can do everything" even though the server refuses; don't trust that block for this case.
- **VCS connections:** creating and managing them is admin-only. *Naming* one on a workspace (which gives that workspace every repo the credential reaches) needs one of: platform admin, the connection's `owner-email`, a role whose `allow-labels` match the connection's labels, or already owning a workspace on it. `allow-all` does **not** count (checked in the 2.0.1 code). So: keep connections admin-owned and don't aim engineer roles' labels at them.

Lab role (`config/rbac.tf`): `engineer-readonly` = `workspace-permission: read` + `allow-all: true` +
`deny_names: [terrapod-config]`. Its effective capabilities are the `*:read` set plus
`state:read-metadata`, so no raw state download. Check it any time with `python3 scripts/rbac_check.py`.

## Poking at it

```sh
curl -s https://terrapod.localhost:8443/.well-known/terraform.json   # what terraform discovers
kubectl -n terrapod get pods,jobs                                     # API, web, listener, runner Jobs
kubectl -n argocd get applications terrapod terrapod-datastores
python3 infra/terrapod/scripts/watch_runs.py localstack-cli           # follow a workspace's runs
python3 infra/terrapod/scripts/rbac_check.py                          # what engineer-readonly allows
```

API basics:
- **Native API:** `/api/v1/...` (roles, role-assignments, users, workspaces, agent-pools, vcs-connections, ...).
- **CLI surface:** `/api/tfe/v2/...` (`organizations/default/workspaces`, `runs`, `vars`, `varsets`, ...).
- **Programmatic login:** `POST /api/v1/auth/local/authorize` (email, password, S256 PKCE challenge) returns a code. `POST /api/v1/auth/token` (form: `grant_type=authorization_code`, `code`, `code_verifier`) returns a `session_token`. Send it as `Authorization: Bearer <token>`. `scripts/tp.py` does this.
- **Long-lived tokens:** `POST /api/v1/users/{user_id}/authentication-tokens` (`scripts/mint_token.py`).
- **Workspace create** doesn't take a pool or a version; set `agent-pool-id` and `engine-version` with a follow-up `PATCH /api/tfe/v2/workspaces/{id}`. The provider handles this for you.

## Quick answers

- **Does it work with OpenTofu?** Yes; engine and version are chosen per workspace (the lab's default engine is `tofu`; the demo workspaces set `terraform`).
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
