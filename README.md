# Cloud Operations Platform — Major: Software Delivery Platform

GitOps platform repository for **Project 2 (UCLL Cloud Operations 2026–2027)**. Every commit to [`Med23B/demo-app`](https://github.com/Med23B/demo-app) is tested, built into an immutable container image by digest, signed keyless with Cosign + SLSA provenance, rolled out as a canary in `dev`, and promoted to `prod` (vcluster) only through a gated pull request.

Full chronological documentation, commands, incidents, and evidence live in [`docs/runbook.md`](./docs/runbook.md).

---

## Architecture

```text
Developer ──push──> Med23B/demo-app (GitHub Actions)
                        │
        ┌───────────────┼───────────────┐
        ▼               ▼               ▼
      test            build          promote
  (all branches)   (main only)     (opens PR)
                        │               │
                        ▼               ▼
              GHCR image @sha256:   Cloud-Operations-Platform (PR)
              + keyless cosign          │ verify-pr.yml (promotion-gate)
              + SLSA provenance         │ ruleset: protect-main
                                        ▼ merge
                                  Argo CD (~3m poll)
                              ┌─────────┴─────────┐
                              ▼                   ▼
                       host cluster (dev)   vcluster (prod)
                       Argo Rollout (2x)    Deployment (1x)
                       + Prometheus check   + Kyverno admission
                       + Postgres (1Gi)     (verify-demo-app-signature)
```

- **Two repositories:** application code/CI in [`Med23B/demo-app`](https://github.com/Med23B/demo-app); cluster desired state (YAML only) in this repository.
- **No cluster credentials in CI:** GitHub Actions never talks to Kubernetes; Argo CD pulls from Git.
- **Supply-chain security:** immutable `sha-<commit>` tags deployed strictly by `@sha256:` digest, keyless Sigstore/Cosign signing, SLSA v1 build provenance, SHA-pinned actions, minimal job permissions, and Kyverno enforcement in `prod` (`required: true`, `verifyDigest: true`).

---

## Repository layout

```text
Cloud-Operations-Platform/
├── .github/workflows/verify-pr.yml        # PR promotion gates (render-manifests, image-signature, promotion-gate)
├── apps/
│   ├── podinfo/podinfo.yaml               # Initial GitOps verification app (1 replica)
│   └── demo-app/
│       ├── base/                          # Shared Namespace + Service
│       └── overlays/
│           ├── dev/                       # Rollout, AnalysisTemplate, Postgres, expand/contract hooks, loadgen, HTTPRoute, digest
│           └── prod/                      # Deployment, prod digest (no HTTPRoute, in-memory fallback)
├── argocd/
│   ├── podinfo-app.yaml                   # Argo CD Application for podinfo
│   ├── prod-policies-app.yaml             # Argo CD Application managing Kyverno policy on prod
│   └── applicationsets/demo-app.yaml      # Cluster-generator ApplicationSet (dev + prod)
├── policies/prod/
│   └── verify-demo-app-signature.yaml     # Kyverno ImageValidatingPolicy (Git-managed)
├── docs/
│   ├── runbook.md                         # Full chronological runbook & troubleshooting log
│   └── evidence/                          # Prometheus screenshots (rss-canary.png, rss-oomkilled.png)
└── renovate.json                          # Action pinning; ignores demo-app image (managed by CI/PRs)
```

---

## Requirements status

**11 / 11 minimal requirements + both failure experiments completed** (details and evidence in [`docs/runbook.md`](./docs/runbook.md)):

| # | Requirement | Status | Key implementation |
|---|---|---|---|
| R1 | Two envs (`dev`, `prod` vcluster) + ApplicationSet cluster generator | Done | `argocd/applicationsets/demo-app.yaml` (`env` label, `preserveResourcesOnDeletion: true`) |
| R2 | Test every branch, build `main` only, immutable tags, deploy by digest | Done | `demo-app/.github/workflows/ci.yml` + Kustomize `images:` digest |
| R3 | CI never talks to a cluster; Argo CD pulls from Git | Done | CI opens PRs only; Argo CD reconciles from `main` |
| R4 | `dev` → `prod` promotion PR blocked unless tests, policies & signature pass | Done | `.github/workflows/verify-pr.yml` + ruleset `protect-main` (`promotion-gate`, `if: always()`) |
| R5a | Keyless Cosign signing + SLSA provenance | Done | `cosign sign --yes` + `actions/attest-build-provenance` |
| R5b | `prod` refuses unsigned images at admission | Done | `policies/prod/verify-demo-app-signature.yaml` (dry-run tested: unsigned denied, signed admitted, unrelated denied) |
| R6 | Argo Rollouts canary + Prometheus `AnalysisTemplate` auto-rollback | Done | `overlays/dev/rollout.yaml` + `analysis-template.yaml` (`ERROR_RATE="0.2"` aborted in ~2m 31s) |
| R7 | Expand/contract DB migration through a canary | Done | `postgres.yaml`, `PreSync` expand, canary, `PostSync` contract (`DO '...'` fix), final `items(id, display_name)` |
| R8 | Renovate keeps deps updated; auto-merge rules defined & justified | Done | `demo-app/renovate.json` (npm patch/minor after `test` + 3d; actions/Dockerfile/majors manual) |
| R9a | Third-party actions pinned to commit SHAs | Done | Every `uses:` in both repos carries a full SHA + `# vN` comment |
| R9b | Minimal job permissions | Done | Default `contents: read`; only `build` adds `packages`, `id-token`, `attestations` |

**Honest scope notes / trade-offs:**
- **Canary & DB location:** Both run in `dev` (host cluster) because Argo Rollouts and Prometheus live on the host, the single control-plane node is at ~78% CPU requests (`1525m`), and `prod` Kyverno `required: true` blocks `postgres:16-alpine`. `prod` runs a `Deployment` with in-memory fallback (`DATABASE_URL` unset).
- **R7 dual-write:** The dual-write (`v2`) release was skipped during the canary; a `v1` pod wrote `zeta` with `display_name = NULL` (subsequently backfilled), demonstrating in practice why dual-write matters.
- **R4 policy step:** `promotion-checks` verifies Kustomize rendering (exactly 1 digest in `prod`) and `cosign verify` (matching the prod Kyverno identity regexp offline); standalone `kyverno apply` in CI was deferred.
- **Helm charts:** Prometheus (`31.0.0`), Argo Rollouts (`v1.10.2`), Kyverno (`v1.20.0`), and vcluster (`0.38.0`) were installed manually (not managed as Argo CD apps-of-apps), so Renovate cannot track those charts.

---

## How to rebuild / bootstrap

Point `kubectl` at the target cluster (Windows PowerShell):

```powershell
$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"
kubectl config current-context   # my-omni-student-mohamed-bya
```

Full step-by-step bootstrap commands (including secret creation, vcluster registration, and manual Helm installs) are documented in [`docs/runbook.md`](./docs/runbook.md) sections **4–11**:

1. Install **Argo CD** (`kubectl apply -n argocd --server-side --force-conflicts -f ...`).
2. Install **vcluster `prod`** (`vcluster-0.38.0` in `vcluster-prod`), register `cluster-dev` and `cluster-prod` Secrets in `argocd` (`env: dev|prod`, `server: https://prod.vcluster-prod:443`).
3. Install **Prometheus** (`monitoring`), **Argo Rollouts** (`argo-rollouts`), and **Kyverno** inside the `prod` vcluster (`kyverno`).
4. Create the dev Postgres secret:
   ```powershell
   kubectl -n demo-app create secret generic postgres-credentials --from-literal=password='<PASSWORD>'
   ```
5. Apply GitOps entrypoints:
   ```powershell
   kubectl apply -f argocd/podinfo-app.yaml
   kubectl apply -f argocd/applicationsets/demo-app.yaml
   kubectl apply -f argocd/prod-policies-app.yaml
   ```

*(Never commit kubeconfigs, cluster Secrets, or personal access tokens. `PLATFORM_REPO_TOKEN` lives only in `demo-app` GitHub Actions Secrets and expires ~2027-02-23.)*

---

## How a release & promotion work

1. **Developer pushes to `Med23B/demo-app` `main`** → Actions runs `test` → `build` (digest + Cosign + SLSA provenance) → `promote`.
2. **CI opens a PR** on this repo updating only the `digest:` in `apps/demo-app/overlays/dev/kustomization.yaml`.
3. **`verify-pr.yml`** runs `render-manifests`, `image-signature`, and `promotion-gate` (required by ruleset `protect-main`).
4. Merge the PR → Argo CD syncs `demo-app-dev` → Argo Rollouts runs canary (`50%` → `90s` pause → Prometheus `AnalysisTemplate` `>= 0.95` success rate).
5. **Promote to `prod`:** open a separate PR updating `digest:` in `apps/demo-app/overlays/prod/kustomization.yaml` → `promotion-gate` verifies the new prod digest signature → merge → Argo CD syncs `demo-app-prod` → Kyverno re-verifies at admission.

---

## Failure experiments

| Experiment | Caught by `AnalysisTemplate`? | Detection time | Impact | Key takeaway |
|---|---|---|---|---|
| **20% error rate** (`ERROR_RATE="0.2"`, rev 2) | **Yes — auto-aborted** (`demo-app-866b68cc64-2-2`: `0.9209`, `0.9220` < `0.95`) | **~2m 31s** from `setWeight: 50` | ~412 canary reqs, ~82 est. HTTP 500s | Success-rate canary reliably protects users from elevated 5xx errors |
| **Slow memory leak** (`LEAK_BYTES_PER_REQUEST="32768"`, rev 10) | **No — promoted to 100%** (`demo-app-5c5c6b49d6-10-2`: `[1, 1, 1]`) | Never caught by canary (**~21 min** to `OOMKilled`, exit `137`) | Both pods restarted (`qbnpx` 21m 33s, `dh9vc` 20m 50s) | Success-rate-only analysis is blind to RSS growth; catching slow leaks needs `deriv(process_resident_memory_bytes[5m])` + runtime alerts |

![Early canary window: leaking pod climbs 81.3 → 99+ MiB while healthy pods stay flat](./docs/evidence/rss-canary.png)

![Full 30m staircase and OOMKilled sawtooth (182 MiB RSS → 82 MiB reset at 01:15Z)](./docs/evidence/rss-oomkilled.png)

---

## Key Architecture Decisions

| Decision | Choice | Rejected alternatives & why |
|---|---|---|
| How a new digest reaches Git | **PR opened by CI** | Argo CD Image Updater / Renovate — CI PR adds no extra cluster component, creates an explicit review point, and hooks directly into `protect-main` |
| Deployment strategy | **Canary** | Blue/green — assignment asks for canary, and blue/green requires a full duplicate fleet on a tight single-node cluster (`78%` CPU requests) |
| Image reference | **Digest (`@sha256:`)** | Mutable tags — tags can be moved; digests pin exact signed bytes |
| Cross-repo CI auth | **Fine-grained PAT (single repo)** | Broad PAT / cluster kubeconfig — minimal blast radius (GitHub App is preferable long-term) |
| Second environment | **vcluster (`prod`)** | Second physical cluster — single-node lab constraint |
| Renovate auto-merge | **npm patch/minor after `test` + 3d** | Auto-merging actions, Dockerfile, or majors — supply-chain and breakage risk where PR tests do not validate runtime |

Full rationale, incidents, troubleshooting table, and commands are in [`docs/runbook.md`](./docs/runbook.md).
