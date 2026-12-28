# Project 2: Software Delivery Platform (runbook)

Living document. Every step, config, evolution and fix from the project, **kept in chronological order** so nothing from earlier steps is removed â€” historical configs stay intact and newer changes are added in later sections. Every command used here, including the debugging ones, is explained in section 13.

Last updated: 2026-12-28 Â· Shell used: Windows PowerShell

Start every new terminal with:

```powershell
$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"
kubectl config current-context    # must print my-omni-student-mohamed-bya
```

---

## 0. Status

| # | Step | Status |
|---|------|--------|
| 1 | Connect kubectl to the Omni cluster | Done |
| 2 | Install Argo CD | Done |
| 3 | GitOps repo + podinfo deployed by Argo CD | Done |
| 4 | `demo-app` repo (code, tests, Dockerfile) | Done |
| 5 | GitHub Actions: test, build, push image by digest | Done |
| 6 | CI opens a PR on the GitOps repo with the new digest | Done |
| 7 | `demo-app` deployed through Argo CD, full loop verified | Done |
| 8 | Sign images with cosign (keyless) + build provenance | Done |
| 9 | Pin all actions to commit SHAs (via Renovate) | Done |
| 10 | Second environment (vcluster) + ApplicationSet | Done |
| 11 | Kyverno on prod: reject unsigned images | Done |
| 12 | Argo Rollouts canary + Prometheus AnalysisTemplate | Done |
| 13 | Expand/contract DB migration through a canary | Done |
| 14 | Renovate auto-merge policy, minimal permissions review | Done |
| 15 | Failure experiments (20% errors, slow memory leak) | Done |

### Assignment requirements tracker

Mapped one-to-one to the assignment text. **Done** means the behaviour was demonstrated with evidence (an output, a log, a screenshot). Minimal requirements: **11 / 11 done**.

| # | Requirement | Status | Evidence / note |
|---|-------------|--------|-----------------|
| R1 | Two environments (dev, prod) on separate clusters (vcluster allowed), both managed by Argo CD through an ApplicationSet with a cluster generator | Done | vcluster `prod` registered in Argo CD; ApplicationSet `demo-app` with a cluster generator created `demo-app-dev` and `demo-app-prod`, both Synced and Healthy (sections 11.1â€“11.10) |
| R2 | Tests on every branch; images built only for deployment branches; immutable tags; deploy by digest | Done | `ci.yml`: `test` on all branches, `build` on `main`, tag `sha-<commit>`, manifest uses `image@sha256:` (section 8) |
| R3 | CI never talks to a cluster; Argo CD pulls from Git | Done | CI only builds images and opens PRs on the platform repo |
| R4 | Dev to prod promotion by PR, blocked unless tests pass, policies pass and the image is signed | Done | `.github/workflows/verify-pr.yml` (`promotion-checks`); ruleset `protect-main` requiring `promotion-gate`; PR #20 unsigned red / signed green; devâ†’prod promotion demo (`0b0588c` â†’ `96f55909...`) (section 11.17) |
| R5a | Images signed keyless with cosign and carry build provenance | Done | `cosign verify` passed; `cosign tree` shows signature and SLSA provenance (section 8.5) |
| R5b | Prod cluster refuses unsigned images at admission | Done | Kyverno v1.20.0 in the prod vcluster with `verify-demo-app-signature`: unsigned demo-app denied ("no signatures found"), signed admitted, unrelated denied (section 11.12). Deployed from Git by `prod-policies` (section 11.13) |
| R6 | Argo Rollouts canary with a Prometheus AnalysisTemplate; broken release rolls back automatically | Done | `apps/demo-app/overlays/dev` runs `Rollout/demo-app` (2 replicas, `setWeight: 50` â†’ `pause: 90s` â†’ `AnalysisTemplate/demo-app-success-rate`); revision 2 (`ERROR_RATE="0.2"`) failed checks #2 and #3 (`0.9209`, `0.9220` < `0.95`) and auto-aborted back to stable RS `85d4f84bd` (section 11.16) |
| R7 | Database schema change shipped through a canary with expand and contract | Done | Postgres dev-only; v1 `items(id, name NOT NULL)`; expand PreSync Job; v3 canary `AnalysisRun demo-app-5d6959c655-8-2 Successful`; contract PostSync Job (`DO '...'` single quotes); final schema `items(id, display_name)` with 6 rows (section 11.19) |
| R8 | Renovate keeps images, charts and actions up to date; auto-merge rules defined and justified | Done | `demo-app/renovate.json` (npm patch/minor auto-merge after 3 days; actions, Dockerfile, majors manual); platform `renovate.json` ignores `ghcr.io/med23b/demo-app` and enables `helpers:pinGitHubActionDigests`; manual Helm chart scope limit documented (sections 8.6 & 11.18) |
| R9a | Third-party actions pinned to a commit SHA | Done | Every `uses:` line in `demo-app/.github/workflows/ci.yml` and `Cloud-Operations-Platform/.github/workflows/verify-pr.yml` carries a SHA and `# vN` comment |
| R9b | Every job has the minimal permissions it needs | Done | Workflow default `contents: read`; `build` adds `packages`, `id-token`, `attestations`; `promote` and all `verify-pr.yml` jobs are `contents: read` |

| Item | Status | Note |
|------|--------|------|
| Decision: how a new tag reaches Git | Decided | PR from CI (reasoning in section 15) |
| Decision: canary or blue/green | Decided | Canary (reasoning in section 15) |
| Kyverno policy managed from Git (hardening of R5b) | Done | `prod-policies` is Synced and Healthy; Argo CD adopted the existing policy (section 11.13) |
| Failure experiment: 20% error rate release | Done (exact 500 count optional) | Caught by Prometheus `AnalysisTemplate` in ~2m 31s from `setWeight: 50` (151s); ~412 requests hit canary, ~82 estimated HTTP 500s (section 11.16) |
| Failure experiment: slow memory leak release | Done | `LEAK_BYTES_PER_REQUEST="32768"` (PR #34): **missed** by `AnalysisTemplate` (`demo-app-5c5c6b49d6-10-2` `[1, 1, 1]` `Successful` â†’ promoted to 100%); leaked at ~`+5 MiB/min` to **`OOMKilled` (exit code 137)** on both pods (`qbnpx` 21m 33s, `dh9vc` 20m 50s) (section 11.20) |
| Extra: DORA metrics | To do | From Git and Argo CD events |
| Extra: SBOM per image, block promotion on fixable critical vulnerabilities | To do | |
| Extra: Gateway API traffic router for an exact canary share | To do | Envoy Gateway already runs on the cluster |

All **11 / 11 minimal requirements** and **both failure experiments** are complete, and `LEAK_BYTES_PER_REQUEST` has been reverted to `"0"` in `dev`. Only optional housekeeping and extras remain (section 17). Watch the single node: measured CPU requests were **78%** (~425m free) after adding Postgres and the second dev replica.

---

## 1. Architecture

```
developer â”€â”€pushâ”€â”€> demo-app repo â”€â”€> GitHub Actions
                                        â”‚
                      â”Œâ”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”¼â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”
                      â–¼                 â–¼                  â–¼
                    test              build             promote
                  (all branches)   (main only)     (opens a PR)
                                        â”‚                  â”‚
                                        â–¼                  â–¼
                               GHCR image by digest   GitOps repo (PR)
                                                       â”‚ verify-pr.yml
                                                       â”‚ (protect-main)
                                                       â–¼ merge
                                            Cloud-Operations-Platform (Git)
                                                            â–²
                                              pulls every ~3 min
                                                            â”‚
                                                         Argo CD â”€â”€> host (dev) / vcluster (prod)
```

Rules of the design:

- **Two repos.** `demo-app` holds code, Dockerfile and CI. `Cloud-Operations-Platform` holds only YAML: the desired state of the cluster.
- **CI never talks to the cluster.** It only builds images and opens PRs. Argo CD pulls from Git.
- **Images are tagged immutably** (`sha-<commit>`) and **deployed by digest** (`image@sha256:...`).
- **`Cloud-Operations-Platform/main` is protected** by the ruleset `protect-main` (added in R4, section 11.17). `demo-app/main` has no ruleset.
- **Decision made:** a new image reaches Git through a **PR opened by CI** (not Argo CD Image Updater, not Renovate).

---

## 2. Environment facts

| Item | Value |
|------|-------|
| Omni cluster | `student-mohamed-bya` (https://omni.ucll.cloud) |
| Cluster OS | Talos Linux, 1 control-plane node |
| API server | `https://kubernetes.ucll.cloud` |
| kubectl context | `my-omni-student-mohamed-bya` |
| Permissions | cluster-admin (can create CRDs and ClusterRoles) |
| GitOps repo | https://github.com/Med23B/Cloud-Operations-Platform (branch `main`, ruleset `protect-main`) |
| App repo | https://github.com/Med23B/demo-app (branch `main`, no ruleset) |
| Image | `ghcr.io/med23b/demo-app` (**lowercase**, package is public) |
| Gateway | Envoy Gateway, `default` Gateway in `envoy-gateway-system` |
| Storage | `local-path` is the default storage class |
| Metrics | Metrics API not available, so `kubectl top` fails |
| Capacity | Node has about 2 CPUs; requests were 53% CPU and 29% memory before the vcluster. Latest measured snapshot (2026-12-25, Postgres + 2 dev replicas): CPU requests `1525m (78%)`, memory requests `3040Mi (41%)`, limits `1200m (61%)` / `7838Mi (108%)`, ephemeral-storage `2Gi (5%)` / `11Gi (32%)`; see section 13.12 |
| Prometheus | Installed by hand in the host cluster: Helm release `prometheus` in namespace `monitoring`, chart `prometheus-31.0.0` (Prometheus v3.16.0), chart version not pinned. Internal URL: `http://prometheus-server.monitoring.svc.cluster.local` (port `80`, ClusterIP `10.111.245.206`). Settings: Alertmanager, kube-state-metrics and node-exporter disabled, persistence off (data is lost when the pod restarts), requests 50m CPU / 128Mi, limit 512Mi. `--set pushgateway.enabled=false` did not take effect (the pushgateway pod still runs, ClusterIP `10.110.105.245:9091`), the key for that subchart is different. demo-app has Prometheus scrape annotations. Status, Targets in the UI shows the `kubernetes-pods` job with 4 of 4 up, including the dev pod (namespace `demo-app`) and the prod pod (namespace `vcluster-prod`, name ending `-x-demo-app-x-prod`): pods synced from the vcluster are real pods on the host, so one Prometheus sees both environments |
| Argo Rollouts | Installed by hand in the host cluster only: `kubectl apply -n argo-rollouts --server-side --force-conflicts -f https://github.com/argoproj/argo-rollouts/releases/latest/download/install.yaml` (the `latest` URL pins nothing), running `v1.10.2` (pod `argo-rollouts-88797f77-7qdjv`, 1/1 Running). Not installed in the prod vcluster |
| Kyverno (prod) | Installed by hand with Helm inside the prod vcluster (namespace `kyverno`, 1 replica per controller, chart version not pinned). Policy `verify-demo-app-signature` (an ImageValidatingPolicy) was first applied by hand and is now deployed from Git (`policies/prod`) by the Application `prod-policies` |
| Prod access | Argo CD reaches the vcluster at `https://prod.vcluster-prod:443` (its certificate lists `prod.vcluster-prod`, not the `.svc` form) |
| vcluster (prod) | Release `prod` in namespace `vcluster-prod`, chart `vcluster-0.38.0`, Kubernetes v1.36.6 inside (host v1.37.1), data on a 5Gi `local-path` volume |
| Postgres (dev only) | Deployment `postgres` in `demo-app` (`postgres:16-alpine`), 1 replica, `strategy: Recreate`, 1Gi `local-path` PVC `postgres-data`, svc `postgres:5432`, req 50m/64Mi, limit 256Mi, bootstrap Secret `postgres-credentials` (section 11.19) |
| Hostnames | `podinfo.109.co.ucll.cloud`, `demo.109.co.ucll.cloud` (the second is untested; use port-forward to verify) |
| Local folders | `~\Desktop\CLoudOps-Project2\Cloud-Operations-Platform`, `...\demo-app`, and `...\evidence` (local only, not in Git) |
| OKD cluster | Separate course cluster (`api.okd.ucll.cloud`), not used in this project |

What Omni shows: Omni manages the machines (node health, Kubernetes version) and its cluster view also has an **All Pods** list (namespace, pod, phase, node, restarts, age, image). That list can be paginated, filtered or slightly behind, so treat `kubectl get pods -A` as the source of truth and the Argo CD UI as the best view of what Git wants. A list missing pods you know exist (for example no Envoy Gateway or kube-system networking pods) is a partial view, not proof they are gone.

---

## 3. Tools needed

| Tool | Why | Install |
|------|-----|---------|
| kubectl | Talk to the cluster | Already installed |
| kubelogin (`kubectl oidc-login`) | Browser login used by the Omni kubeconfig | `brew install int128/kubelogin/kubelogin`, or `kubectl krew install oidc-login`, or on Windows download `kubelogin_windows_amd64.zip` from https://github.com/int128/kubelogin/releases, rename `kubelogin.exe` to `kubectl-oidc_login.exe`, put it next to `kubectl.exe` |
| git + GitHub account | Repos | Already installed |
| Node.js 20+ (started on 22; Renovate later bumped to 26) | Run the demo app locally | https://nodejs.org |
| VS Code | Editing | Already installed |
| cosign | Verify signatures (step 8) | `winget install sigstore.cosign` (Windows registers the command as `cosign-windows-amd64`, see section 8.5) |
| Helm | Install vcluster / Kyverno / Prometheus | `winget install Helm.Helm` (restart VS Code afterwards) |

---

## 4. Connect to the cluster

### 4.1 Get the kubeconfig

In Omni: open the cluster, click **Download kubeconfig**. Save it as `~\.kube\cloudops.yaml` (a separate file, so it doesn't overwrite other configs such as the OKD one).

The file contains no secrets. It points at `https://kubernetes.ucll.cloud` and logs in through the browser:

```yaml
apiVersion: v1
kind: Config
clusters:
  - cluster:
      server: https://kubernetes.ucll.cloud
    name: my-omni-student-mohamed-bya
contexts:
  - context:
      cluster: my-omni-student-mohamed-bya
      namespace: default
      user: my-omni-student-mohamed-bya-mohamed.bya@student.ucll.be
    name: my-omni-student-mohamed-bya
current-context: my-omni-student-mohamed-bya
users:
- name: my-omni-student-mohamed-bya-mohamed.bya@student.ucll.be
  user:
    exec:
      apiVersion: client.authentication.k8s.io/v1
      args:
        - oidc-login
        - get-token
        - --oidc-issuer-url=https://omni.ucll.cloud/oidc
        - --oidc-client-id=native
        - --oidc-extra-scope=cluster:student-mohamed-bya
      command: kubectl
      env: null
      interactiveMode: IfAvailable
      provideClusterInfo: false
```

### 4.2 Point kubectl at it (every new terminal)

```powershell
$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"
kubectl config current-context     # must print my-omni-student-mohamed-bya
kubectl get nodes                  # browser opens for the UCLL login; node must be Ready
kubectl auth can-i create customresourcedefinitions    # yes
kubectl auth can-i create clusterrole                  # yes
```

`$env:KUBECONFIG` only lasts for the current terminal. VS Code opens a new terminal each time, so this line is needed again. Always check `kubectl config current-context` before anything that changes the cluster, because the OKD config lives in the same machine.

---

## 5. Install Argo CD

```powershell
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl -n argocd get pods
```

`--server-side` avoids the "annotation too long" error on Argo CD's large CRDs. Wait until every pod is `Running`.

### 5.1 Open the UI

Admin password (user is `admin`):

```powershell
$p = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}"
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($p))
```

Port-forward (keep this window open; set `$env:KUBECONFIG` in it first):

```powershell
kubectl -n argocd port-forward svc/argocd-server 8080:443
```

Open https://localhost:8080 and accept the certificate warning (self-signed).

After you change the password in the UI (User Info, Update password), the secret above still returns the **old initial password**. That is normal: `argocd-initial-admin-secret` is only a one-time convenience, and a changed password is stored hashed in `argocd-secret` instead. Use your new password. To remove the stale value:

```powershell
kubectl -n argocd delete secret argocd-initial-admin-secret
```

In the UI, the empty-looking filter headings (Projects, Clusters, Namespaces, ...) are just collapsed menus. The numbers that matter are Health and Sync status.

---

## 6. GitOps repo and first app (podinfo)

### 6.1 Layout (initial)

```
Cloud-Operations-Platform/
â”œâ”€â”€ apps/
â”‚   â”œâ”€â”€ podinfo/podinfo.yaml        # what should run
â”‚   â””â”€â”€ demo-app/demo-app.yaml
â””â”€â”€ argocd/
    â”œâ”€â”€ podinfo-app.yaml            # tells Argo CD where to look
    â””â”€â”€ demo-app-app.yaml
```

Each app gets its own folder under `apps/` and its own Application file under `argocd/`. With `prune: true`, deleting a folder from Git deletes the app from the cluster.

Create the repo on GitHub (public, so Argo CD needs no credentials), clone it outside any other git repo, then:

```powershell
mkdir apps\podinfo, argocd
```

### 6.2 `apps/podinfo/podinfo.yaml`

*(Later scaled to `replicas: 1` in section 11.2 to free CPU for the vcluster.)*

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: podinfo
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: podinfo
  namespace: podinfo
  labels:
    app: podinfo
spec:
  replicas: 2
  selector:
    matchLabels:
      app: podinfo
  template:
    metadata:
      labels:
        app: podinfo
    spec:
      containers:
        - name: web
          image: ghcr.io/stefanprodan/podinfo:6.7.0
          ports:
            - name: http
              containerPort: 9898
          readinessProbe:
            httpGet:
              path: /readyz
              port: http
          livenessProbe:
            httpGet:
              path: /healthz
              port: http
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              memory: 128Mi
---
apiVersion: v1
kind: Service
metadata:
  name: podinfo
  namespace: podinfo
spec:
  selector:
    app: podinfo
  ports:
    - name: http
      port: 80
      targetPort: http
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: podinfo
  namespace: podinfo
spec:
  parentRefs:
    - name: default
      namespace: envoy-gateway-system
  hostnames:
    - podinfo.109.co.ucll.cloud
  rules:
    - backendRefs:
        - name: podinfo
          port: 80
```

### 6.3 `argocd/podinfo-app.yaml`

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: podinfo
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/Med23B/Cloud-Operations-Platform.git
    targetRevision: main
    path: apps/podinfo
  destination:
    server: https://kubernetes.default.svc
    namespace: podinfo
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

`https://kubernetes.default.svc` means "the cluster Argo CD itself runs in". `targetRevision` must match the branch name (`git branch --show-current`).

### 6.4 Push and register

```powershell
git add .
git commit -m "Add podinfo and Argo CD application"
git push
kubectl apply -f argocd\podinfo-app.yaml       # the only manual apply per app
kubectl -n argocd get applications              # Synced + Healthy
kubectl -n podinfo get pods
```

podinfo already existed in the cluster from class (deployed by hand). Argo CD adopted it without disruption because the manifests matched.

### 6.5 Prove GitOps works

1. Change `replicas` in `podinfo.yaml`, commit, push. Pods scale on their own.
2. Scale to 0 through Git and back. Pods disappear and return.
3. Self-heal: `kubectl -n podinfo scale deployment podinfo --replicas=5`. Argo CD reverts it to what Git says.

### 6.6 Why changes aren't instant

Argo CD polls Git every ~3 minutes; it isn't notified of pushes. To skip the wait:

```powershell
kubectl -n argocd annotate application <name> argocd.argoproj.io/refresh=hard --overwrite
```

Or click **Refresh** in the UI. Optional faster polling (30s):

```powershell
kubectl -n argocd patch configmap argocd-cm --type merge -p '{"data":{"timeout.reconciliation":"30s"}}'
kubectl -n argocd rollout restart deployment argocd-repo-server
kubectl -n argocd rollout restart statefulset argocd-application-controller
```

A GitHub webhook would make it instant, but it needs Argo CD reachable from the internet (not done).

---

## 7. The app repo (`demo-app`) â€” initial version

A small Node.js app with Prometheus metrics and an injectable error rate (`ERROR_RATE`), used for canary and failure experiments. *(Later evolved: Postgres `/items` endpoints + `express ^5.0.0` + `pg ^8.23.1` + `node:26-alpine` in section 11.19, and `LEAK_BYTES_PER_REQUEST` toggle in section 11.20.)*

```
demo-app/
â”œâ”€â”€ .github/workflows/ci.yml
â”œâ”€â”€ .gitignore
â”œâ”€â”€ Dockerfile                  # capital D (Linux CI is case-sensitive)
â”œâ”€â”€ package.json
â”œâ”€â”€ package-lock.json           # must be committed, `npm ci` needs it
â”œâ”€â”€ renovate.json               # added in step 9 (section 8.6)
â”œâ”€â”€ server.js
â””â”€â”€ server.test.js
```

### 7.1 `package.json` (initial)

```json
{
  "name": "demo-app",
  "version": "1.0.0",
  "main": "server.js",
  "scripts": {
    "start": "node server.js",
    "test": "node --test"
  },
  "dependencies": {
    "express": "^4.21.2",
    "prom-client": "^15.1.3"
  }
}
```

### 7.2 `server.js` (initial)

```js
const express = require('express');
const client = require('prom-client');

const app = express();
const VERSION = process.env.APP_VERSION || 'dev';
const ERROR_RATE = parseFloat(process.env.ERROR_RATE || '0');

client.collectDefaultMetrics();
const requests = new client.Counter({
  name: 'http_requests_total',
  help: 'Total HTTP requests',
  labelNames: ['status'],
});

app.get('/healthz', (req, res) => res.send('ok'));

app.get('/', (req, res) => {
  if (Math.random() < ERROR_RATE) {
    requests.inc({ status: '500' });
    return res.status(500).json({ version: VERSION, error: 'injected' });
  }
  requests.inc({ status: '200' });
  res.json({ version: VERSION, message: 'hello from demo-app' });
});

app.get('/metrics', async (req, res) => {
  res.set('Content-Type', client.register.contentType);
  res.end(await client.register.metrics());
});

if (require.main === module) {
  app.listen(8080, () => console.log(`demo-app ${VERSION} on :8080`));
}

module.exports = app;
```

### 7.3 `server.test.js` (initial)

```js
const test = require('node:test');
const assert = require('node:assert');
const app = require('./server');

test('GET / returns 200 and a version', async () => {
  const server = app.listen(0);
  const { port } = server.address();
  const res = await fetch(`http://localhost:${port}/`);
  const body = await res.json();
  assert.strictEqual(res.status, 200);
  assert.ok(body.version);
  server.close();
});
```

### 7.4 `Dockerfile` (initial)

```dockerfile
FROM node:22-alpine
WORKDIR /app
ARG APP_VERSION=dev
ENV APP_VERSION=$APP_VERSION
COPY package*.json ./
RUN npm ci --omit=dev
COPY server.js ./
USER node
EXPOSE 8080
CMD ["node", "server.js"]
```

The two `APP_VERSION` lines make the commit SHA visible at `/`, which proves which build is running.

### 7.5 `.gitignore`

```
node_modules
```

### 7.6 Test locally

```powershell
npm install
npm test
node server.js
# second terminal:
curl.exe http://localhost:8080/
curl.exe http://localhost:8080/metrics
```

### 7.7 Fix: Dockerfile name case

If git stored it as `dockerfile`, rename in two steps (Windows ignores case):

```powershell
git mv dockerfile Dockerfile.tmp
git mv Dockerfile.tmp Dockerfile
```

---

## 8. CI: GitHub Actions

### 8.1 Behaviour

| Job | Runs on | Does |
|-----|---------|------|
| `test` | every push, every branch | `npm ci`, `npm test` |
| `build` | `main` only, after `test` | builds image, pushes `ghcr.io/med23b/demo-app:sha-<commit>`, exposes the digest, signs it keyless with cosign, attaches build provenance |
| `promote` | after `build` | clones the GitOps repo, swaps the digest, opens a PR |

Permissions are minimal: workflow default is `contents: read`; only `build` gets `packages: write`, `id-token: write` and `attestations: write`.

### 8.2 `.github/workflows/ci.yml` (step 9 pinned version â€” historical)

> [!NOTE]
> **Historical snapshot (step 9):** Renovate later bumped these SHAs to `v7` / `v4` / `node-version: 26` (and `Dockerfile` to `node:26-alpine`, `package.json` to `express ^5.0.0` + `pg ^8.23.1`). See the current live versions in **section 11.18**.

```yaml
name: ci

on:
  push:
    branches: ["**"]

permissions:
  contents: read

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4
      - uses: actions/setup-node@49933ea5288caeca8642d1e84afbd3f7d6820020 # v4
        with:
          node-version: 22
          cache: npm
      - run: npm ci
      - run: npm test

  build:
    needs: test
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    outputs:
      digest: ${{ steps.build.outputs.digest }}
    permissions:
      contents: read
      packages: write
      id-token: write
      attestations: write
    env:
      IMAGE: ghcr.io/med23b/demo-app
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4
      - uses: docker/setup-buildx-action@8d2750c68a42422c14e847fe6c8ac0403b4cbd6f # v3
      - uses: docker/login-action@c94ce9fb468520275223c153574b00df6fe4bcc9 # v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - id: build
        uses: docker/build-push-action@10e90e3645eae34f1e60eeb005ba3a3d33f178e8 # v6
        with:
          context: .
          push: true
          build-args: APP_VERSION=${{ github.sha }}
          tags: ${{ env.IMAGE }}:sha-${{ github.sha }}
      - run: echo "${{ env.IMAGE }}@${{ steps.build.outputs.digest }}" >> "$GITHUB_STEP_SUMMARY"
      - uses: sigstore/cosign-installer@398d4b0eeef1380460a10c8013a76f728fb906ac # v3
      - name: Sign image (keyless)
        env:
          DIGEST: ${{ steps.build.outputs.digest }}
        run: cosign sign --yes "${IMAGE}@${DIGEST}"
      - uses: actions/attest-build-provenance@4d101475d8b20a2381f78447822ac1eab6504dd8 # v4
        with:
          subject-name: ${{ env.IMAGE }}
          subject-digest: ${{ steps.build.outputs.digest }}
          push-to-registry: true

  promote:
    needs: build
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - name: Open PR on the platform repo
        env:
          GH_TOKEN: ${{ secrets.PLATFORM_REPO_TOKEN }}
          IMAGE: ghcr.io/med23b/demo-app
          DIGEST: ${{ needs.build.outputs.digest }}
          SHA: ${{ github.sha }}
        run: |
          git clone "https://x-access-token:${GH_TOKEN}@github.com/Med23B/Cloud-Operations-Platform.git" platform
          cd platform
          git config user.name "ci-bot"
          git config user.email "ci-bot@users.noreply.github.com"
          BRANCH="bump-demo-app-${SHA::7}"
          git checkout -b "$BRANCH"
          sed -i -E "s#digest: sha256:[0-9a-f]{64}#digest: ${DIGEST}#" apps/demo-app/overlays/dev/kustomization.yaml
          git commit -am "demo-app: deploy ${SHA::7}"
          git push origin "$BRANCH"
          gh pr create --repo Med23B/Cloud-Operations-Platform --base main --head "$BRANCH" \
            --title "demo-app: deploy ${SHA::7}" \
            --body "Image ${IMAGE}@${DIGEST} built from commit ${SHA}"
```

Notes:

- The image name is hardcoded **lowercase**: GHCR rejects uppercase and the username `Med23B` has a capital.
- `test`, `build` and `promote` must all sit at 2-space indentation. A `promote:` indented under `build` is a syntax error.
- Actions are pinned to commit SHAs by Renovate (section 8.6). The `# vN` comment keeps the readable version.

### 8.3 Make the image pullable

First push creates a **private** package. On GitHub: profile, **Packages**, `demo-app`, **Package settings**, change visibility to **public**. Otherwise the cluster can't pull it without an image pull secret.

### 8.4 The cross-repo token

GitHub's built-in `GITHUB_TOKEN` can't write to another repo, so `promote` uses a fine-grained personal access token.

1. GitHub, Settings, Developer settings, Personal access tokens, **Fine-grained tokens**, Generate new token.
2. Resource owner `Med23B`, expiration 90 days (expires around **2027-02-23**).
3. Repository access: **Only select repositories**, then `Cloud-Operations-Platform`.
4. Permissions: **Contents: Read and write**, **Pull requests: Read and write**, Metadata read-only (automatic). Nothing else.
5. Copy the token (shown once).
6. In `demo-app`: Settings, Secrets and variables, Actions, new secret **`PLATFORM_REPO_TOKEN`** (exact name).

### 8.5 Sign images and attach provenance (keyless)

Why: prod refuses images that were not signed by this repo's workflow (step 11). "Keyless" means there is no key file to store: the workflow gets a short-lived identity from GitHub (OIDC), Sigstore issues a certificate for it, and the signature records which repo and workflow produced the image.

- Permissions `id-token: write` and `attestations: write` on `build` only.
- `sigstore/cosign-installer`, then `cosign sign --yes "${IMAGE}@${DIGEST}"`.
- `actions/attest-build-provenance` with `push-to-registry: true`.

**Install cosign on Windows**

```powershell
winget install sigstore.cosign
```

winget registers the command as `cosign-windows-amd64`, and an already-open terminal does not see the new PATH. Fully close and reopen VS Code, then:

```powershell
Set-Alias cosign cosign-windows-amd64
cosign version
```

If still not found, download the exe directly:

```powershell
mkdir $HOME\tools -Force
Invoke-WebRequest -Uri "https://github.com/sigstore/cosign/releases/download/v3.1.5/cosign-windows-amd64.exe" -OutFile "$HOME\tools\cosign.exe"
Set-Alias cosign "$HOME\tools\cosign.exe"
```

Make the alias permanent:

```powershell
if (!(Test-Path $PROFILE)) { New-Item -Force $PROFILE | Out-Null }
Add-Content $PROFILE 'Set-Alias cosign cosign-windows-amd64'
```

**Verify an image**

```powershell
cosign verify ghcr.io/med23b/demo-app@sha256:<64 hex characters> `
  --certificate-identity-regexp "https://github.com/Med23B/demo-app/.*" `
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Verified result (cosign 3.1.5): claims validated, transparency-log entry verified offline, certificate chained to trusted Sigstore CA. Entry type: `https://slsa.dev/provenance/v1`.

Check what is attached to an image:

```powershell
cosign tree ghcr.io/med23b/demo-app@sha256:<64 hex characters>
```

Verified result: image carries a signature (`sha256-<digest>.sig`) and a `https://slsa.dev/provenance/v1` attestation attached as an OCI referrer.

### 8.6 Renovate: initial install and action pinning (step 9)

*(Later expanded with auto-merge policy and platform rules for R8 â€” see section 11.18.)*

**Install**

1. https://github.com/apps/renovate, Install, account `Med23B`, **Only select repositories**: `demo-app` and `Cloud-Operations-Platform`.
2. Accept permissions (scoped to the two selected repos).
3. Mend onboarding: **Renovate Only** (free), mode **Scan and Alert**.

**Initial config** in `demo-app/renovate.json`:

```json
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": ["config:recommended", "helpers:pinGitHubActionDigests"]
}
```

**What happened**

- Renovate opened a "Pin dependencies" PR (all seven actions pinned) and a second PR bumping `attest-build-provenance` from v2 to v4.
- `build` and `promote` show as skipped on PRs because they only run on `main`. The first real test of a bumped signing/attest action is the first build on `main` after merging.
- Merging the pin PR first caused a merge conflict on the second PR; fix was ticking the "rebase/retry" checkbox so Renovate rebuilt it.
- Dependency Dashboard flags `prom-client` as deprecated with no replacement available (informational).

---

## 9. Deploy `demo-app` through Argo CD (original single-file version â€” historical)

Note: `demo-app` was later restructured into a Kustomize base with `dev` and `prod` overlays and deployed by an ApplicationSet (section 11.7), then switched to `Rollout` in `dev` / `Deployment` in `prod` (section 11.16). Preserved here for reference.

### 9.1 `apps/demo-app/demo-app.yaml` (historical)

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: demo-app
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-app
  namespace: demo-app
  labels:
    app: demo-app
spec:
  replicas: 2
  selector:
    matchLabels:
      app: demo-app
  template:
    metadata:
      labels:
        app: demo-app
    spec:
      containers:
        - name: web
          image: ghcr.io/med23b/demo-app@sha256:<DIGEST>
          ports:
            - name: http
              containerPort: 8080
          env:
            - name: ERROR_RATE
              value: "0"
          readinessProbe:
            httpGet:
              path: /healthz
              port: http
          livenessProbe:
            httpGet:
              path: /healthz
              port: http
          resources:
            requests:
              cpu: 25m
              memory: 64Mi
            limits:
              memory: 128Mi
---
apiVersion: v1
kind: Service
metadata:
  name: demo-app
  namespace: demo-app
spec:
  selector:
    app: demo-app
  ports:
    - name: http
      port: 80
      targetPort: http
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: demo-app
  namespace: demo-app
spec:
  parentRefs:
    - name: default
      namespace: envoy-gateway-system
  hostnames:
    - demo.109.co.ucll.cloud
  rules:
    - backendRefs:
        - name: demo-app
          port: 80
```

### 9.2 `argocd/demo-app-app.yaml` (historical)

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: demo-app
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/Med23B/Cloud-Operations-Platform.git
    targetRevision: main
    path: apps/demo-app
  destination:
    server: https://kubernetes.default.svc
    namespace: demo-app
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

### 9.3 Push and register

```powershell
git add .
git commit -m "Add demo-app deployed by digest"
git push
kubectl apply -f argocd\demo-app-app.yaml
kubectl -n argocd get applications
kubectl -n demo-app get pods
```

---

## 10. The full loop (how a release happens)

1. Change code in `demo-app`, commit, push to `main`.
2. Actions runs `test`, `build`, `promote`. All green.
3. A PR `demo-app: deploy <sha>` appears on `Cloud-Operations-Platform`. Its diff is **one changed `digest:` line in `apps/demo-app/overlays/dev/kustomization.yaml`**.
4. Wait for `promotion-gate` green (`verify-pr.yml`, section 11.17), then merge the PR.
5. Argo CD picks it up (or force it):
   ```powershell
   kubectl -n argocd annotate application demo-app-dev argocd.argoproj.io/refresh=hard --overwrite
   kubectl -n demo-app get rollout demo-app -w
   ```
6. Verify the running image and version:
   ```powershell
   kubectl -n demo-app get rollout demo-app -o jsonpath="{.spec.template.spec.containers[0].image}"
   kubectl -n demo-app port-forward svc/demo-app 8081:80
   curl.exe http://localhost:8081/
   ```
   `version` in the JSON must equal the full commit SHA.
7. **`prod` does not move automatically.** To promote: run local `cosign verify` on the dev digest, open a PR updating `apps/demo-app/overlays/prod/kustomization.yaml`, wait for `promotion-gate` green, merge, and refresh `demo-app-prod`.

If a push doesn't change the built image, the digest is identical and `promote` fails with "nothing to commit". Change the code and push again.

---

## 11. Second environment, security, canary, promotion gates, Renovate, DB migration & failure experiments

### 11.1 Check the cluster can take a vcluster

```powershell
kubectl get storageclass
kubectl top nodes
kubectl describe node | Select-String -Pattern "Allocated resources:" -Context 0,10
```

- Storage class: `local-path (default)`.
- `kubectl top nodes`: "Metrics API not available" (harmless: Rollouts uses Prometheus).
- Node requests before vcluster: CPU 1045m (53%), memory 2128Mi (29%).

### 11.2 Free some CPU

```powershell
cd $HOME\Desktop\CLoudOps-Project2\Cloud-Operations-Platform
(Get-Content apps\podinfo\podinfo.yaml) -replace 'replicas: \d+','replicas: 1' | Set-Content apps\podinfo\podinfo.yaml
git add .
git commit -m "Scale podinfo to 1 replica to free CPU"
git push
```

### 11.3 Install Helm and create the vcluster

```powershell
winget install Helm.Helm
helm version
$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"
kubectl config current-context
helm upgrade --install prod vcluster `
  --repo https://charts.loft.sh `
  --namespace vcluster-prod --create-namespace
kubectl -n vcluster-prod get pods -w
```

**Result (2026-11-26):**
- Chart `vcluster-0.38.0`, app version `0.38.0`.
- `prod-0` Running and ready in ~50s; synced CoreDNS pod `coredns-<hash>-x-kube-system-x-prod` appeared (synced pods use `<pod>-x-<virtual ns>-x-<vcluster name>`).
- PVC `data-prod-0` `Bound`, 5Gi, `local-path`.
- vcluster Kubernetes `v1.36.6` (host `v1.37.1`).
- `prod-0` requests: syncer 200m CPU / 256Mi (limit 4Gi), init container 40m / 64Mi. Node before install (after podinfo scale-down): CPU 945m (48%), mem 2000Mi (27%).
- Talos `would violate PodSecurity "restricted:latest"` warning and early `Startup probe failed ... connection refused` events are harmless.

### 11.4 If `prod-0` does not become ready

```powershell
kubectl -n vcluster-prod describe pod prod-0
kubectl -n vcluster-prod logs prod-0
kubectl -n vcluster-prod get pvc
helm -n vcluster-prod status prod
```

### 11.5 Incident: private key printed, and the rotation

What happened: `Select-String` on the multi-line decoded vcluster kubeconfig printed the entire file including `client-key-data`. Risk was low (admin only on empty `prod` vcluster, internal ClusterIP, `localhost:8443`), but it was rotated immediately:

```powershell
kubectl delete namespace vcluster-prod
kubectl get namespace vcluster-prod        # repeat until NotFound
helm upgrade --install prod vcluster `
  --repo https://charts.loft.sh `
  --version 0.38.0 `
  --namespace vcluster-prod --create-namespace
kubectl -n vcluster-prod get pods -w       # Ctrl+C once both pods are 1/1 Running
```

CA check script (safe â€” CA is public):

```powershell
$cfg  = kubectl -n vcluster-prod get secret vc-prod -o jsonpath="{.data.config}"
$yaml = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($cfg))
$m    = [regex]::Match($yaml, 'certificate-authority-data:\s*(\S+)')
$pem  = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($m.Groups[1].Value))
$der  = [Convert]::FromBase64String(($pem -replace '-----[^-]+-----','' -replace '\s',''))
$cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($der)
"NotBefore:  $($cert.NotBefore.ToUniversalTime())"
"Serial:     $($cert.SerialNumber)"
"Thumbprint: $($cert.Thumbprint)"
```

| Field | Old CA (2026-11-25 install) | New CA |
|-------|------------------------------|--------|
| Not before | 2026-11-25 23:59:00 UTC | Time after reinstall |
| Serial | `DB8955D6436E00` | Different |
| Thumbprint (SHA-1) | `E9FEF56A0DD9A1C8AEA4C5C98F5F65EB32EBFAAE` | Different |

Rules learned: split decoded secret into lines before `Select-String`; never print a kubeconfig or run `kubectl get secret <name> -o yaml` on a secret with keys; `kubectl describe secret <name>` is safe (names and sizes only).

### 11.6 Register `prod` and `dev` in Argo CD

```powershell
kubectl -n vcluster-prod describe secret vc-prod
```

Result: `certificate-authority` (1107 bytes), `client-certificate` (1155), `client-key` (1675), `config`, `token`.

Create `cluster-prod` Secret (copies base64 values without printing them):

```powershell
$ca   = kubectl -n vcluster-prod get secret vc-prod -o jsonpath="{.data.certificate-authority}"
$cert = kubectl -n vcluster-prod get secret vc-prod -o jsonpath="{.data.client-certificate}"
$key  = kubectl -n vcluster-prod get secret vc-prod -o jsonpath="{.data.client-key}"
if ($ca -and $cert -and $key) {
  $cfgJson = '{"tlsClientConfig":{"insecure":false,"caData":"' + $ca + '","certData":"' + $cert + '","keyData":"' + $key + '"}}'
  @"
apiVersion: v1
kind: Secret
metadata:
  name: cluster-prod
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: cluster
    env: prod
type: Opaque
stringData:
  name: prod
  server: https://prod.vcluster-prod:443
  config: '$cfgJson'
"@ | kubectl apply -f -
} else { Write-Host "A key name is missing: compare with the describe output" }
Remove-Variable ca, cert, key, cfgJson -ErrorAction SilentlyContinue
```

Create `cluster-dev` Secret:

```powershell
@"
apiVersion: v1
kind: Secret
metadata:
  name: cluster-dev
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: cluster
    env: dev
type: Opaque
stringData:
  name: dev
  server: https://kubernetes.default.svc
  config: '{"tlsClientConfig":{"insecure":false}}'
"@ | kubectl apply -f -
```

Verify:

```powershell
kubectl -n argocd get secrets -l argocd.argoproj.io/secret-type=cluster
kubectl -n argocd get applications
```

Secrets live inside the cluster only (not in Git or on the laptop). Recreate after any vcluster reinstall (`kubectl -n argocd delete secret cluster-prod` first).

### 11.7 Restructure `demo-app` and add the ApplicationSet

Initial Kustomize layout *(later evolved in section 11.16 when `deployment.yaml` moved into `overlays/prod/`)*:

```
apps/demo-app/
â”œâ”€â”€ base/                      # shared: namespace, deployment (no digest), service
â”‚   â”œâ”€â”€ kustomization.yaml
â”‚   â”œâ”€â”€ namespace.yaml
â”‚   â”œâ”€â”€ deployment.yaml
â”‚   â””â”€â”€ service.yaml
â””â”€â”€ overlays/
    â”œâ”€â”€ dev/                   # adds HTTPRoute + dev digest
    â”‚   â”œâ”€â”€ kustomization.yaml
    â”‚   â””â”€â”€ httproute.yaml
    â””â”€â”€ prod/                  # prod digest only (no HTTPRoute â€” no Gateway API in vcluster)
        â””â”€â”€ kustomization.yaml
argocd/applicationsets/demo-app.yaml
```

Step 1: detach the old Application first (no finalizer â†’ pods stay alive):

```powershell
$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"
kubectl -n argocd get application demo-app -o jsonpath="{.metadata.finalizers}"
kubectl -n argocd delete application demo-app
kubectl -n demo-app get pods
```

Step 2: render locally before pushing:

```powershell
kubectl kustomize apps\demo-app\overlays\dev
kubectl kustomize apps\demo-app\overlays\prod
```

Step 3: create `argocd/applicationsets/demo-app.yaml` (includes `preserveResourcesOnDeletion: true` added in section 11.10):

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: demo-app
  namespace: argocd
spec:
  goTemplate: true
  goTemplateOptions: ["missingkey=error"]
  syncPolicy:
    preserveResourcesOnDeletion: true
  generators:
    - clusters:
        selector:
          matchExpressions:
            - key: env
              operator: Exists
  template:
    metadata:
      name: 'demo-app-{{ .metadata.labels.env }}'
    spec:
      project: default
      source:
        repoURL: https://github.com/Med23B/Cloud-Operations-Platform.git
        targetRevision: main
        path: 'apps/demo-app/overlays/{{ .metadata.labels.env }}'
      destination:
        server: '{{ .server }}'
        namespace: demo-app
      syncPolicy:
        automated:
          prune: true
          selfHeal: true
```

Apply once: `kubectl apply -f argocd\applicationsets\demo-app.yaml`.

### 11.8 Error: certificate name mismatch on prod, and the fix

`demo-app-prod` failed with `ComparisonError`:

```
tls: failed to verify certificate: x509: certificate is valid for kubernetes.default.svc.cluster.local,
kubernetes.default.svc, kubernetes.default, kubernetes, localhost, *.nodes.vcluster.com,
*.prod.vcluster-prod.nodes.vcluster.com, my-host.com, prod, prod.vcluster-prod, not prod.vcluster-prod.svc
```

Fix via patch file (PowerShell-safe):

```powershell
$pf = "$env:TEMP\cluster-prod-patch.json"
'{"stringData":{"server":"https://prod.vcluster-prod:443"}}' | Set-Content $pf -Encoding ascii
kubectl -n argocd patch secret cluster-prod --type merge --patch-file $pf
Remove-Item $pf
kubectl -n argocd get application demo-app-prod -o jsonpath="{.spec.destination.server}"
kubectl -n argocd annotate application demo-app-prod argocd.argoproj.io/refresh=hard --overwrite
```

### 11.9 Result

```
demo-app-dev    Synced   Healthy
demo-app-prod   Synced   Healthy
podinfo         Synced   Healthy
```

Synced prod pod runs in host namespace `vcluster-prod` as `demo-app-68899778c-5gjvn-x-demo-app-x-prod`.

### 11.10 Follow-ups for R1

1. **`preserveResourcesOnDeletion: true` (done):** verified with `kubectl -n argocd get applicationset demo-app -o jsonpath="{.spec.syncPolicy}"` and confirmed `demo-app-dev` has no finalizer.
2. **CI `promote` points at dev overlay (done):** `sed -i -E "s#digest: sha256:[0-9a-f]{64}#digest: ${DIGEST}#" apps/demo-app/overlays/dev/kustomization.yaml`.
3. **Verified dev moves, prod waits:** dev `sha256:593db276...` vs prod `sha256:ca3391cf...` (at start).
4. **Still open:** prod has no HTTPRoute (internal only).

### 11.11 Kyverno and the signature policy in prod

Installed by hand inside the prod vcluster (port-forward `svc/prod 8443:443`):

```powershell
helm repo add kyverno https://kyverno.github.io/kyverno/
helm repo update
helm upgrade --install kyverno kyverno/kyverno `
  --namespace kyverno --create-namespace `
  --set admissionController.replicas=1 `
  --set backgroundController.replicas=1 `
  --set cleanupController.replicas=1 `
  --set reportsController.replicas=1 `
  --set admissionController.resources.requests.cpu=50m `
  --set admissionController.resources.requests.memory=128Mi `
  --set backgroundController.resources.requests.cpu=25m `
  --set backgroundController.resources.requests.memory=64Mi `
  --set cleanupController.resources.requests.cpu=25m `
  --set cleanupController.resources.requests.memory=64Mi `
  --set reportsController.resources.requests.cpu=25m `
  --set reportsController.resources.requests.memory=64Mi
```

*(Note: admission controller still reserved `100m` CPU because its resource key differs in this chart version; chart unpinned, app `v1.20.0`.)*

`policies/prod/verify-demo-app-signature.yaml`:

```yaml
apiVersion: policies.kyverno.io/v1
kind: ImageValidatingPolicy
metadata:
  name: verify-demo-app-signature
spec:
  attestors:
    - name: githubActionsKeyless
      cosign:
        keyless:
          identities:
            - issuer: https://token.actions.githubusercontent.com
              subjectRegExp: https://github\.com/Med23B/demo-app/.*
  matchConstraints:
    resourceRules:
      - apiGroups: [""]
        apiVersions: ["v1"]
        operations: ["CREATE", "UPDATE"]
        resources: ["pods"]
  validationConfigurations:
    required: true
    verifyDigest: true
  validations:
    - expression: >-
        images.containers.filter(image, image.startsWith("ghcr.io/med23b/demo-app")).map(image,
        verifyImageSignatures(image, [attestors.githubActionsKeyless])).all(verified, verified > 0)
      message: demo-app images in prod must be signed keyless by Med23B/demo-app GitHub Actions
```

### 11.12 Testing the policy (R5b)

Terminal A:
```powershell
$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"
kubectl -n vcluster-prod port-forward svc/prod 8443:443
```

Terminal B (temporary vcluster kubeconfig, deleted afterward):
```powershell
$hostKc = "$HOME\.kube\cloudops.yaml"
$kc = "$env:TEMP\vcluster-prod.yaml"
$t  = $env:TEMP
Remove-Item $kc -Force -ErrorAction SilentlyContinue
$ca   = kubectl --kubeconfig=$hostKc -n vcluster-prod get secret vc-prod -o jsonpath="{.data.certificate-authority}"
$cert = kubectl --kubeconfig=$hostKc -n vcluster-prod get secret vc-prod -o jsonpath="{.data.client-certificate}"
$key  = kubectl --kubeconfig=$hostKc -n vcluster-prod get secret vc-prod -o jsonpath="{.data.client-key}"
[IO.File]::WriteAllBytes("$t\vc-ca.crt",   [Convert]::FromBase64String($ca))
[IO.File]::WriteAllBytes("$t\vc-prod.crt", [Convert]::FromBase64String($cert))
[IO.File]::WriteAllBytes("$t\vc-prod.key", [Convert]::FromBase64String($key))
Remove-Variable ca, cert, key
kubectl --kubeconfig=$kc config set-cluster vcluster-prod --server=https://localhost:8443 --certificate-authority="$t\vc-ca.crt" --embed-certs=true
kubectl --kubeconfig=$kc config set-credentials vcluster-prod-admin --client-certificate="$t\vc-prod.crt" --client-key="$t\vc-prod.key" --embed-certs=true
kubectl --kubeconfig=$kc config set-context vcluster-prod --cluster=vcluster-prod --user=vcluster-prod-admin
kubectl --kubeconfig=$kc config use-context vcluster-prod
Remove-Item "$t\vc-ca.crt", "$t\vc-prod.crt", "$t\vc-prod.key" -Force
```

Run tests:
```powershell
$env:KUBECONFIG = "$env:TEMP\vcluster-prod.yaml"
kubectl get ns
kubectl -n demo-app run unsigned-ours --image=ghcr.io/med23b/demo-app@sha256:c79325de9c637f4b7cab574efe9434ef2d413bf5b50618e4d3c7bd087046c0df --dry-run=server
kubectl -n demo-app run signed-ours --image=ghcr.io/med23b/demo-app@sha256:229b49afb10417b904dca2a142cc9f3303416f6ccffbfea67410b6ba385f7f3f --dry-run=server
kubectl get imagevalidatingpolicy verify-demo-app-signature -o yaml
```

Results:
| Test | Result |
|------|--------|
| `nginx:alpine` | Denied by `ivpol.validate.kyverno.svc-fail`: "no policy performed a signature or attestation check on it" (`required: true`) |
| Unsigned demo-app | Denied: `attestor "githubActionsKeyless": failed to verify cosign signatures: no signatures found` |
| Signed demo-app | `pod/signed-ours created (server dry run)`: admitted |

Cleanup:
```powershell
$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"
Remove-Item "$env:TEMP\vcluster-prod.yaml" -Force
Test-Path "$env:TEMP\vcluster-prod.yaml"
```

### 11.13 Move the Kyverno policy into Git (done)

`argocd/prod-policies-app.yaml`:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: prod-policies
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/Med23B/Cloud-Operations-Platform.git
    targetRevision: main
    path: policies/prod
  destination:
    name: prod
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

No finalizer (deleting Application won't remove prod protection). Applied to host cluster: `Synced` / `Healthy`, `imagevalidatingpolicy.policies.kyverno.io/verify-demo-app-signature configured`.

### 11.14 Load generator in dev (initial version â€” updated in 11.19)

Initial `apps/demo-app/overlays/dev/loadgen.yaml`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: loadgen
  namespace: demo-app
  labels:
    app: loadgen
spec:
  replicas: 1
  selector:
    matchLabels:
      app: loadgen
  template:
    metadata:
      labels:
        app: loadgen
    spec:
      containers:
        - name: curl
          image: curlimages/curl:8.11.1
          command: ["/bin/sh", "-c"]
          args:
            - |
              while true; do
                for i in 1 2 3 4 5; do curl -s -o /dev/null http://demo-app/; done
                sleep 1
              done
          resources:
            requests:
              cpu: 10m
              memory: 16Mi
            limits:
              memory: 32Mi
```

*(In R7, section 11.19, `curl -s -o /dev/null http://demo-app/items` was added inside the loop.)*

Both `demo-app` (logs only once at startup) and `loadgen` (`-s -o /dev/null`) suppress per-request logging, and Prometheus stores a single counter series per `status` label â€” ~6M cumulative requests (14 days Ã— 86,400s Ã— 5 req/s â‰ˆ 6.05M) do not grow pod logs, CoreDNS logs, or Prometheus storage.

### 11.15 Known issue: Kyverno reports controller restarts (found 2026-12-21)

- Admission, background and cleanup controllers had 3 restarts (last during node restart 14 days earlier), but `kyverno-reports-controller` had **226 restarts** over 22 days.
- `kubectl -n vcluster-prod describe pod <reports pod> | Select-String -Pattern "Last State:" -Context 0,7` â†’ `Terminated, Reason: Completed, Exit Code: 0` (NOT OOMKilled).
- Previous log sequence: cosign verify (`20:36:31`) â†’ `lookup ghcr.io: i/o timeout` (`20:38:44`) â†’ `Failed to update lease ... context deadline exceeded` (`20:38:54`) â†’ `leadership lost, stopped leading` â†’ clean exit 0.
- `kubectl -n vcluster-prod logs prod-0 --since-time="2026-12-21T20:30:00Z" --timestamps | Select-String -Pattern "error|timeout|deadline|slow|locked"`: found `Slow SQL ... total time: 1.067s` (INSERT) and `1.017s` (`PRAGMA wal_checkpoint(FULL)`). Kine compaction was healthy (751 rows in 16 ms).
- **Full CoreDNS check (completed 2026-12-21):** both host CoreDNS pods (`coredns-f98564579-vbc2k`, `coredns-f98564579-vbcfb`) and vcluster CoreDNS (`coredns-df8c87f55-hpws2-x-kube-system-x-prod`) logged **zero** `timeout`, `SERVFAIL`, `i/o`, `refused`, `error`, `fail`, `loop` or `EOF` lines since `2026-12-21T20:30:00Z` (all checked with `--tail=-1`; repeated `No files matching import glob pattern: /etc/coredns/custom/*.server` every ~24s is harmless reload noise). Both Corefiles have `errors` enabled (host also has `log . { class error }`), `kube-dns-x-kube-system-x-prod` (`10.104.251.3:53`) points to `10.244.0.63:1053`, and NetworkPolicies exist only in `argocd`.
- **Decision:** leave as documented limitation of a small single-node cluster (admission controller stable; disable `reportsController.enabled=false` if ever needed).

### 11.16 R6 â€” Argo Rollouts canary and Prometheus `AnalysisTemplate` in `dev` (done)

Moved `deployment.yaml` from `base/` to `overlays/prod/` so `dev` runs `Rollout` + `AnalysisTemplate` without conflicting with a `Deployment`, while `prod` stays unchanged on `Deployment`:

```
apps/demo-app/
â”œâ”€â”€ base/
â”‚   â”œâ”€â”€ kustomization.yaml     # namespace.yaml + service.yaml only
â”‚   â”œâ”€â”€ namespace.yaml
â”‚   â””â”€â”€ service.yaml
â””â”€â”€ overlays/
    â”œâ”€â”€ dev/
    â”‚   â”œâ”€â”€ kustomization.yaml # ../../base + rollout + analysis-template + httproute + loadgen (+ R7 postgres/migrate-contract) + images: digest
    â”‚   â”œâ”€â”€ rollout.yaml       # 2 replicas, canary 50% â†’ pause 90s â†’ analysis
    â”‚   â”œâ”€â”€ analysis-template.yaml
    â”‚   â”œâ”€â”€ httproute.yaml
    â”‚   â””â”€â”€ loadgen.yaml
    â””â”€â”€ prod/
        â”œâ”€â”€ kustomization.yaml # ../../base + deployment.yaml + images: digest
        â””â”€â”€ deployment.yaml    # 1 replica
```

`apps/demo-app/overlays/dev/analysis-template.yaml`:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: AnalysisTemplate
metadata:
  name: demo-app-success-rate
  namespace: demo-app
spec:
  metrics:
    - name: success-rate
      interval: 30s
      count: 3
      successCondition: len(result) > 0 && result[0] >= 0.95
      failureLimit: 1
      provider:
        prometheus:
          address: http://prometheus-server.monitoring.svc.cluster.local
          query: |
            sum(rate(http_requests_total{namespace="demo-app",status="200"}[2m]))
            /
            sum(rate(http_requests_total{namespace="demo-app"}[2m]))
```

`apps/demo-app/overlays/dev/rollout.yaml` (initial R6 version â€” `PGPASSWORD`/`DATABASE_URL` added in R7, `LEAK_BYTES_PER_REQUEST` toggled in 11.20):

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Rollout
metadata:
  name: demo-app
  namespace: demo-app
  labels:
    app: demo-app
spec:
  replicas: 2
  revisionHistoryLimit: 3
  selector:
    matchLabels:
      app: demo-app
  strategy:
    canary:
      steps:
        - setWeight: 50
        - pause: { duration: 90s }
        - analysis:
            templates:
              - templateName: demo-app-success-rate
  template:
    metadata:
      labels:
        app: demo-app
      annotations:
        prometheus.io/scrape: "true"
        prometheus.io/path: "/metrics"
        prometheus.io/port: "8080"
    spec:
      containers:
        - name: web
          image: ghcr.io/med23b/demo-app
          ports:
            - name: http
              containerPort: 8080
          env:
            - name: ERROR_RATE
              value: "0"
          readinessProbe:
            httpGet:
              path: /healthz
              port: http
          livenessProbe:
            httpGet:
              path: /healthz
              port: http
          resources:
            requests:
              cpu: 25m
              memory: 64Mi
            limits:
              memory: 128Mi
```

Kustomize's `images:` block injects the `sha256:` digest directly into `Rollout/demo-app`, so CI's `sed` command needed no changes.

**Rollback evidence (revision 2, `ERROR_RATE="0.2"`):**
- Revision 1 (`85d4f84bd`, `ERROR_RATE="0"`): initial deploy (canary steps skipped as expected).
- `22:42:03Z`: `RolloutUpdated` to revision 2 (`866b68cc64`).
- `22:42:16Z`: `setWeight: 50` completed (1 stable + 1 canary); paused `90s`.
- `22:43:47Z`: `AnalysisRun demo-app-866b68cc64-2-2` started; #1 = **`1`** (`Successful`, Prometheus 60s scrape warm-up lag).
- `22:44:17Z`: #2 = **`0.9209134851944204`** (`Failed` < `0.95`).
- `22:44:47Z`: #3 = **`0.921985815602837`** (`Failed` < `0.95`).
- Result: `failed (2) > failureLimit (1)` â†’ `RolloutAborted` â†’ stable RS `85d4f84bd` scaled `1 â†’ 2`, canary RS `866b68cc64` scaled `1 â†’ 0`.
- Detection time: **~2m 31s** from `setWeight: 50` (151s). Estimated impact: ~412 canary reqs, **~82 HTTP 500s**.
- Optional improvement: bump `pause: 90s` â†’ `120s`â€“`150s` to avoid warm-up `[1]` measurement.
- Restored `ERROR_RATE="0"` afterward; `prod` untouched.

### 11.17 R4 â€” Promotion PR gates (done)

**File on disk:** `Cloud-Operations-Platform/.github/workflows/verify-pr.yml` (`name: promotion-checks`).

```yaml
name: promotion-checks

on:
  pull_request:
    branches: [main]

permissions:
  contents: read

env:
  IMAGE: ghcr.io/med23b/demo-app

jobs:
  render-manifests:
    name: render-manifests
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
      - name: Render the dev overlay
        run: kubectl kustomize apps/demo-app/overlays/dev > /tmp/dev.yaml
      - name: Render the prod overlay
        run: kubectl kustomize apps/demo-app/overlays/prod > /tmp/prod.yaml
      - name: Prod must reference demo-app by exactly one digest
        run: |
          count="$(grep -cE 'image: ghcr\.io/med23b/demo-app@sha256:[0-9a-f]{64}' /tmp/prod.yaml || true)"
          echo "digest references in prod: $count"
          test "$count" -eq 1

  image-signature:
    name: image-signature
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
      - uses: sigstore/cosign-installer@881c63bd87e38389154debd8331404ce7ca8a3ab # v4.1.4
      - name: Verify the prod image was signed by the demo-app workflow
        run: |
          digest="$(sed -n -E 's/^[[:space:]]*digest:[[:space:]]*(sha256:[0-9a-f]{64}).*/\1/p' apps/demo-app/overlays/prod/kustomization.yaml | head -1)"
          test -n "$digest"
          echo "Checking ${IMAGE}@${digest}"
          cosign verify "${IMAGE}@${digest}" \
            --certificate-identity-regexp 'https://github\.com/Med23B/demo-app/.*' \
            --certificate-oidc-issuer https://token.actions.githubusercontent.com

  promotion-gate:
    name: promotion-gate
    if: always()
    needs: [render-manifests, image-signature]
    runs-on: ubuntu-latest
    steps:
      - name: Every gate must have succeeded
        env:
          RENDER: ${{ needs.render-manifests.result }}
          SIGNATURE: ${{ needs.image-signature.result }}
        run: |
          echo "render-manifests: $RENDER"
          echo "image-signature: $SIGNATURE"
          test "$RENDER" = "success"
          test "$SIGNATURE" = "success"
```

- `if: always()` on `promotion-gate` avoids GitHub treating a skipped required check as passing.
- `image-signature` mirrors prod Kyverno's OIDC issuer + subject regexp offline; Kyverno re-enforces at admission.
- `build` requires `needs: test` and only `build` signs, so valid signature implies tests passed.
- `kyverno apply` CLI job deferred (keyless `ImageValidatingPolicy` offline eval in CI unverified).

**Ruleset `protect-main`:** Active, default branch, bypass empty, require PR (0 approvals), require status check `promotion-gate` only, **require branches up to date = off**, restrict deletions & block force pushes.

**Evidence â€” PR #20:**
- Unsigned `sha256:c79325de...` â†’ `Error: no signatures found` (exit code 10) â†’ `promotion-gate` red â†’ merge blocked.
- Signed `sha256:593db276...` â†’ cosign claims, tlog, and cert chain verified â†’ all 3 checks green â†’ merged â†’ prod pod `demo-app-866fb95b56-qz7jm-x-demo-app-x-prod` running `593db276...`.

**Dev â†’ prod promotion demo (`0b0588c`):**
1. Push `0b0588c` â†’ CI opened PR editing `overlays/dev` only.
2. Merged â†’ `AnalysisRun demo-app-b6f87ffd-4-2 Successful`, `/` returned `version: 0b0588c8...`, `message: hello from the promotion test`; `prod` stayed on `593db276...`.
3. Promotion PR `promote-prod-0b0588c` edited `overlays/prod` to `sha256:96f55909...` â†’ gate green â†’ merged â†’ prod pod `demo-app-6df6c79b4b-ph445-x-demo-app-x-prod` running `96f55909...`.

### 11.18 R8 â€” Renovate auto-merge policy & current bumped versions (done)

| Update type | Auto-merge | Why |
|---|---|---|
| npm patch/minor | Yes, after `test` passes and 3-day release age | Tests catch breakage; age skips the riskiest initial window |
| GitHub Actions | No | Workflows can sign images and write packages |
| Docker base image | No | PRs run tests, not Docker builds |
| Major versions | No | Breaking changes need human review |
| `ghcr.io/med23b/demo-app` | Disabled in platform repo | Digests updated by CI (`dev`) and promotion PRs (`prod`), not Renovate |

**`demo-app/renovate.json` (current on disk):**

```json
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": ["config:recommended", "helpers:pinGitHubActionDigests"],
  "platformAutomerge": false,
  "packageRules": [
    {
      "description": "npm patch and minor updates merge by themselves once the tests pass and the release is 3 days old",
      "matchManagers": ["npm"],
      "matchUpdateTypes": ["patch", "minor"],
      "automerge": true,
      "minimumReleaseAge": "3 days"
    },
    {
      "description": "GitHub Actions never auto-merge: workflows can sign images and write packages",
      "matchManagers": ["github-actions"],
      "automerge": false
    },
    {
      "description": "The Docker base image never auto-merges: pull requests run the tests, not a Docker build",
      "matchManagers": ["dockerfile"],
      "automerge": false
    },
    {
      "description": "Major versions always need a human",
      "matchUpdateTypes": ["major"],
      "automerge": false
    }
  ]
}
```

**`Cloud-Operations-Platform/renovate.json` (current on disk):**

```json
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": [
    "config:recommended",
    "helpers:pinGitHubActionDigests"
  ],
  "packageRules": [
    {
      "description": "demo-app digests are updated by CI (dev) and promotion PRs (prod), not Renovate",
      "matchPackageNames": ["ghcr.io/med23b/demo-app"],
      "enabled": false
    }
  ]
}
```

**Current Renovate-bumped versions on disk (superseding step 9 SHAs in section 8.2):**
- `demo-app/.github/workflows/ci.yml`: `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7`, `actions/setup-node@8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce # v7` (`node-version: 26`), `docker/setup-buildx-action@f87e5991a6d7451dcb8d9637bfbc97413f497069 # v4`, `docker/login-action@8aa5831fb8d48d8f76594c7ddde61ae58019f550 # v4`, `docker/build-push-action@c3c9e263c25d99ce0380d002d59b67737d91b0dc # v7`, `sigstore/cosign-installer@881c63bd87e38389154debd8331404ce7ca8a3ab # v4.1.4`, `actions/attest-build-provenance@4d101475d8b20a2381f78447822ac1eab6504dd8 # v4`.
- `demo-app/Dockerfile`: `FROM node:26-alpine`.
- `demo-app/package.json`: `express ^5.0.0`, `pg ^8.23.1`, `prom-client ^15.1.3`.
- **Scope limit (charts):** Prometheus, Kyverno and vcluster were installed manually with Helm (not in Git), so Renovate cannot track or update them.
- `curlimages/curl` in `loadgen.yaml` remains tracked.

### 11.19 R7 â€” Expand/contract DB migration through a canary (done)

- **Dev only:** Rollouts runs only on the host cluster; `prod` has no `DATABASE_URL` (in-memory fallback) and prod Kyverno `required: true` would block `postgres:16-alpine`.
- **Bootstrap Secret:** `kubectl -n demo-app create secret generic postgres-credentials --from-literal=password='demopg123'`.

**`apps/demo-app/overlays/dev/postgres.yaml`:**

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: postgres-data
  namespace: demo-app
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: postgres
  namespace: demo-app
  labels:
    app: postgres
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: postgres
  template:
    metadata:
      labels:
        app: postgres
    spec:
      containers:
        - name: postgres
          image: postgres:16-alpine
          env:
            - name: POSTGRES_USER
              value: demo
            - name: POSTGRES_DB
              value: demo
            - name: POSTGRES_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: postgres-credentials
                  key: password
            - name: PGDATA
              value: /var/lib/postgresql/data/pgdata
          ports:
            - name: pg
              containerPort: 5432
          readinessProbe:
            exec:
              command: ["pg_isready", "-U", "demo", "-d", "demo"]
            initialDelaySeconds: 5
            periodSeconds: 10
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              memory: 256Mi
          volumeMounts:
            - name: data
              mountPath: /var/lib/postgresql/data
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: postgres-data
---
apiVersion: v1
kind: Service
metadata:
  name: postgres
  namespace: demo-app
spec:
  selector:
    app: postgres
  ports:
    - name: pg
      port: 5432
      targetPort: pg
```

- **Rollout env added:** `PGPASSWORD` (`secretKeyRef: postgres-credentials/password`) and `DATABASE_URL="postgres://demo:$(PGPASSWORD)@postgres:5432/demo"`.
- **`loadgen.yaml` updated:** added `curl -s -o /dev/null http://demo-app/items` inside loop so canary analysis covers DB reads.
- **v1 before snapshot:** `items(id integer NOT NULL, name text NOT NULL)`, rows `(1, alpha)`, `(2, beta)`.

**`apps/demo-app/overlays/dev/migrate-expand.yaml` (`PreSync`, PR #29 `000ed6b` â€” later commented out after contract PR):**

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: demo-app-migrate-expand
  namespace: demo-app
  annotations:
    argocd.argoproj.io/hook: PreSync
    argocd.argoproj.io/hook-delete-policy: BeforeHookCreation
spec:
  backoffLimit: 3
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: psql
          image: postgres:16-alpine
          env:
            - name: PGPASSWORD
              valueFrom:
                secretKeyRef:
                  name: postgres-credentials
                  key: password
          command:
            - psql
            - -h
            - postgres
            - -U
            - demo
            - -d
            - demo
            - -v
            - ON_ERROR_STOP=1
            - -c
            - |
              CREATE TABLE IF NOT EXISTS items (
                id serial PRIMARY KEY,
                name text
              );
              ALTER TABLE items ADD COLUMN IF NOT EXISTS display_name text;
              ALTER TABLE items ALTER COLUMN name DROP NOT NULL;
              UPDATE items SET display_name = name WHERE display_name IS NULL;
          resources:
            requests:
              cpu: 25m
              memory: 32Mi
            limits:
              memory: 64Mi
```

**Incident â€” hook-only commit did not auto-run:** Argo CD excludes hooks from diffing, leaving the Application `Synced`. Fixed with patch-file manual sync:

```powershell
$rev = (git -C "$HOME\Desktop\CLoudOps-Project2\Cloud-Operations-Platform" rev-parse origin/main).Trim()
$json = @"
{"operation":{"sync":{"revision":"$rev","prune":false,"syncStrategy":{"hook":{}}}}}
"@
$json | Set-Content "$env:TEMP\argocd-sync.json" -Encoding ascii
kubectl -n argocd patch application demo-app-dev --type merge --patch-file "$env:TEMP\argocd-sync.json"
Remove-Item "$env:TEMP\argocd-sync.json"
```

Result: `demo-app-migrate-expand Complete 1/1 6s` (`ALTER TABLE` Ã—2, `UPDATE 3`).

**v3 canary (`display_name` only; dual-write v2 skipped):**
- Fixed SQL syntax bug in `POST /items` (`RETURNING` separated from query string).
- Mixed canary pods (`v1` `b1b8128f` + `v3` `5cc184e7`): POST during canary hit `v1` and created `zeta` with `display_name = NULL` (invisible to `v3` until backfilled: `UPDATE items SET display_name = name WHERE display_name IS NULL;`).
- Saved `evidence\items-before-contract.sql` â€” the **expanded** snapshot (both `name` nullable and `display_name`, 5 rows `alpha`â€“`zeta` backfilled).
- `AnalysisRun demo-app-5d6959c655-8-2 Successful`.

**`apps/demo-app/overlays/dev/migrate-contract.yaml` (`PostSync`, active):**

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: demo-app-migrate-contract
  namespace: demo-app
  annotations:
    argocd.argoproj.io/hook: PostSync
    argocd.argoproj.io/hook-delete-policy: BeforeHookCreation
spec:
  backoffLimit: 3
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: psql
          image: postgres:16-alpine
          env:
            - name: PGPASSWORD
              valueFrom:
                secretKeyRef:
                  name: postgres-credentials
                  key: password
          command:
            - psql
            - -h
            - postgres
            - -U
            - demo
            - -d
            - demo
            - -v
            - ON_ERROR_STOP=1
            - -c
            - |
              DO '
              BEGIN
                IF EXISTS (
                  SELECT 1 FROM information_schema.columns
                  WHERE table_name = ''items'' AND column_name = ''name''
                ) THEN
                  UPDATE items SET display_name = name WHERE display_name IS NULL;
                  ALTER TABLE items DROP COLUMN name;
                END IF;
              END;
              ';
          resources:
            requests:
              cpu: 25m
              memory: 32Mi
            limits:
              memory: 64Mi
```

**Incident â€” `DO $$` collapsed to `$`:** First contract Job failed (`ERROR: syntax error at or near "$" / LINE 1: DO $`). Fixed on branch `fix/contract-dollar-quote` with single-quoted `DO '...'` and doubled inner quotes (`''`), manual sync â†’ `demo-app-migrate-contract Complete 1/1 5s`, log `DO`.

**Final state:** `items(id integer NOT NULL, display_name text)`, 6 rows `alpha`â€“`eta` (saved in `evidence\items-after-contract.sql`), `POST /items {"name":"eta"}` â†’ `{"id":6,"name":"eta"}`, Argo CD `Synced Healthy a40a24fa...`.

**Honest caveats & cleanup:** v2 dual-write was skipped (explaining `zeta` NULL before backfill); contract hook backfills before dropping `name`; rolling back to v1/v2 after contract requires re-adding `name`. Cleanup: `kubectl -n demo-app delete job demo-app-migrate-expand` if present; delete merged branches `feat/dev-migrate-expand`, `feat/dev-migrate-contract`, `fix/contract-dollar-quote`.

### 11.20 Step 15 â€” Failure experiment: slow memory leak (done)

Added an opt-in leak toggle to `demo-app/server.js` (`LEAK_BYTES_PER_REQUEST`, default `0`):

```js
const LEAK_BYTES_PER_REQUEST = parseInt(process.env.LEAK_BYTES_PER_REQUEST || '0', 10);
const leakedChunks = [];
// inside app.get('/', ...):
if (LEAK_BYTES_PER_REQUEST > 0) {
  leakedChunks.push(Buffer.alloc(LEAK_BYTES_PER_REQUEST, 1));
}
```

Fill byte `1` forces Linux to fault real RAM pages (visible immediately in `process_resident_memory_bytes`).

- **False-alarm catch (PR #34):** `bump-demo-app-449a6cd` (`cb47fb549`) deployed the inactive toggle (`LEAK_BYTES_PER_REQUEST=0`) while PR #34 (`feat/dev-leak-toggle`, commit `9050942`, `value: "32768"`) was still open. Checking `kubectl -n demo-app get rollout demo-app -o jsonpath="{.spec.template.spec.containers[0].env}"` caught that the env var was absent and the initial `77 â†’ 84 MiB` rise was normal Node.js cold-start warm-up toward the `85â€“89 MiB` baseline.
- **Actual leak run (revision 10, `5c5c6b49d6`, after merging PR #34):**
  - `LEAK_BYTES_PER_REQUEST="32768"` (32 KiB/req, ~5 MiB/min per pod at ~2.5 req/s).
  - `00:53:22Z`: `demo-app-5c5c6b49d6-qbnpx` started; `00:55:02Z`â€“`00:56:02Z`: **`AnalysisRun demo-app-5c5c6b49d6-10-2`** returned **`Successful` (`[1, 1, 1]`)** and **promoted the leaking release to 100% traffic**.
  - Healthy old pods (`cb47fb549`): dead flat at **`85â€“86 MiB`** RSS.
  - Leaking pods (`5c5c6b49d6`): linear diagonal staircase (`qbnpx`: `81.3 â†’ ~182 MiB` RSS; `dh9vc`: `79.7 â†’ ~178 MiB` RSS; ~`+5.0 MiB/min`).
  - Live cgroup v2 check on `qbnpx` at `01:12Z`: `/sys/fs/cgroup/memory.current` = `119,697,408` bytes (`114.15 MiB`) vs `memory.max` = `134,217,728` bytes (`128.00 MiB`) â€” showing **~58 MiB difference** between process RSS (`process_resident_memory_bytes`, includes shared read-only `node`/library pages) and cgroup-charged memory.
  - **`OOMKilled` (Exit Code `137`) on both pods:**
    - `demo-app-5c5c6b49d6-qbnpx`: `00:53:22Z` â†’ `01:14:55Z` (**21m 33s**), restarted in ~3s (`memory.current` dropped to `38,989,824` bytes / `37.18 MiB`, RSS sawtooth `~182 â†’ ~82 MiB`).
    - `demo-app-5c5c6b49d6-dh9vc`: `00:56:03Z` â†’ `01:16:53Z` (**20m 50s**), restarted cleanly (`Restart Count: 1`).

**Evidence screenshots (Prometheus `process_resident_memory_bytes{namespace="demo-app"} / 1024 / 1024`):**

![Early canary window: leaking pod 5c5c6b49d6-qbnpx climbs 81.3 â†’ 88.7 â†’ 93.4 â†’ 99+ MiB while healthy cb47fb549 pods stay flat at 85â€“86 MiB](./evidence/rss-canary.png)

![Full 30m staircase and OOMKilled sawtooth: qbnpx peaks near 182 MiB RSS (128Mi cgroup limit) and resets to ~82 MiB at 01:15Z while dh9vc climbs in parallel toward OOMKilled](./evidence/rss-oomkilled.png)

**Failure experiment comparison (assignment summary):**

| Failure | Caught by `AnalysisTemplate`? | How fast | Traffic affected | Why |
|---|---|---|---|---|
| **20% error rate** (`ERROR_RATE="0.2"`) | **Yes â€” auto-aborted** (`demo-app-866b68cc64-2-2`: `0.9209`, `0.9220` < `0.95`) | **~2m 31s** from `setWeight: 50` | ~412 canary reqs, **~82 est. HTTP 500s** | Drops HTTP 200 success rate directly below `0.95` |
| **Slow memory leak** (`LEAK_BYTES_PER_REQUEST="32768"`) | **No â€” promoted to 100%** (`demo-app-5c5c6b49d6-10-2`: `[1, 1, 1]`) | Never caught by canary (**~21 min** to `OOMKilled` at `128Mi`) | **100% of traffic** promoted onto leaking pods; both pods restarted | Returns 100% HTTP 200 until OOMKill; success-rate-only analysis is blind to RSS growth |

**Cleanup:** `LEAK_BYTES_PER_REQUEST` has been reverted to `"0"` in `apps/demo-app/overlays/dev/rollout.yaml` (the `server.js` toggle stays in code with default `0`, and `prod` never sets the env var).

**Lesson / next improvement:** During the canary window, leaking pods (`81â€“93 MiB`) overlapped healthy pods (`85â€“86 MiB`), so an absolute RSS cap would be fragile â€” catching slow leaks requires a **rate-of-change metric** such as `deriv(process_resident_memory_bytes{namespace="demo-app"}[5m]) * 60 / 1024 / 1024` (healthy â‰ˆ `0.00 MiB/min` vs. leak â‰ˆ `+5.0 MiB/min`) plus runtime memory alerting.

---

## 12. Troubleshooting log

| Symptom | Cause | Fix |
|---------|-------|-----|
| `the server has asked for the client to provide credentials` / `x509 ... localhost:8080` | Wrong or unset `KUBECONFIG` (OKD or default config hitting port-forward) | Set `$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"`, check `current-context`, `kubectl oidc-login clean` if expired |
| `$env:KUBECONFIG` prints junk or does nothing | Terminal was MSYS2 bash, not PowerShell | Use Windows PowerShell |
| `executable kubectl-oidc_login not found` | kubelogin plugin missing | Install it (section 3) |
| Variable set permanently but terminal still uses OKD | User env vars apply only to new terminals | Open new terminal or set per session |
| Pushed a change but pods didn't change | Argo CD polls every ~3 min | Annotate `refresh=hard` or wait |
| Argo CD can't read repo | Repo is private | Make public or add credentials |
| No `Application` resources found | `kubectl apply -f argocd\...yaml` never run | Run the apply |
| Docker build can't find Dockerfile | Committed lowercase `dockerfile` | Two-step `git mv` (section 7.7) |
| `invalid reference format` pushing to GHCR | Uppercase in image name | Use `ghcr.io/med23b/...` |
| Workflow file rejected | `promote:` indented inside `build:` or bad step indent | Jobs at 2 spaces, steps at 6 spaces |
| `promote` fails with 403 | Token missing/wrong name/expired | Recheck `PLATFORM_REPO_TOKEN` (expires ~2027-02-23) |
| Cluster can't pull image | GHCR package private | Make package public |
| `cosign` / `helm` not found after `winget install` | Old PATH / alias `cosign-windows-amd64` | Restart VS Code; `Set-Alias cosign cosign-windows-amd64` |
| `cosign verify` PowerShell redirection error | Pasted `<digest>` literally | Use real `sha256:` + 64 hex |
| Merge conflict on Renovate PR | Both PRs edit same `uses:` line | Tick rebase/retry checkbox |
| Initial admin secret stale after UI password change | New password stored hashed in `argocd-secret` | Use new password; delete initial secret |
| `would violate PodSecurity "restricted:latest"` | Talos warning, weaker enforcement | Warning only; worry only on `forbidden` |
| `Startup probe failed: connection refused` right after install | API server inside vcluster starting | Wait |
| Cluster `prod` `Failed` after vcluster reinstall | Stale CA/cert in `cluster-prod` | Delete and recreate `cluster-prod` (section 11.6) |
| Command printed a private key | `Select-String` on multi-line string | Rotate (section 11.5); split lines before filtering |
| `ComparisonError` `not prod.vcluster-prod.svc` | Cert SAN lists `prod.vcluster-prod` | Patch Secret `server` to `https://prod.vcluster-prod:443` |
| Prometheus `http_requests_total` empty | Labeled counter has no series before first hit | Send request to `/`, wait one scrape |
| Prometheus UI `Network error or unable to reach the server` | Port-forward closed/timed out | Restart `kubectl -n monitoring port-forward svc/prometheus-server 9090:80` |
| `kyverno-reports-controller` 226 restarts (`Completed`, exit 0) | Lease lost after transient `ghcr.io` lookup timeout / slow SQLite disk | Documented single-node limitation (section 11.15) |
| vCluster CoreDNS `*.server` warning every ~24s | Empty optional import glob checked by `reload` | Harmless noise |
| First `AnalysisRun` check returns `[1]` on broken canary | Prometheus 60s scrape interval â†’ `rate([2m])` warm-up lag | Wait for checks #2/#3, or bump `pause` to `120s`â€“`150s` |
| No `AnalysisRun` on first `Rollout` deploy | Revision 1 skips canary steps | Normal; push second revision |
| Red PR mergeable | Skipped required check treated as passing | `if: always()` on `promotion-gate` (section 11.17) |
| Required check not selectable in GitHub ruleset | Must run once on a PR first | Open test PR, then edit `protect-main` |
| `kubectl -n vcluster-prod get deployment demo-app` â†’ `NotFound` | Syncer only copies pods/services to host | Check pod digest, Argo CD UI, or vcluster kubeconfig |
| `fatal: cannot lock ref '...<sha7>'` | Literal `<sha7>` placeholder used | Use real SHA prefix |
| Renovate `Could not determine new digest for update (ghcr.io/med23b/demo-app)` | Digest-only Kustomize image with no tag | Disable `ghcr.io/med23b/demo-app` in platform `renovate.json` |
| Expand/contract Job absent after PR merge | Hook-only commit leaves Argo CD `Synced` | Manual sync (UI or `--patch-file` operation) |
| `Error formatting a string` on inline `kubectl patch` | PowerShell JSON brace quoting | Write JSON to temp file and pass `--patch-file` |
| Contract Job `ERROR: syntax error at or near "$"` / `DO $` | `$$` collapsed to `$` in manifest pipeline | Use single-quoted `DO '...'` with doubled quotes (`''`) |
| `Cannot POST/GET /items` / `port-forward lost connection` | Old pod image or replaced canary pod | Confirm digest and restart port-forward |
| `bind: Only one usage of each socket address` | Old port-forward still running | Use existing window or stop it |
| `PreSync` Job re-runs on each sync | `BeforeHookCreation` + idempotent SQL | Expected (removed in contract PR) |
| PowerShell `The '<' operator is reserved for future use` | Literal `<leaking-pod>` pasted | Use label selector `-l rollouts-pod-template-hash=...` |
| `process_resident_memory_bytes` > `128Mi` without `OOMKilled` yet | RSS includes shared read-only `node`/library pages (~58 MiB higher than cgroup `memory.current`) | Check `/sys/fs/cgroup/memory.current` vs `memory.max` inside pod |
| Pods stay `Pending` | Single control-plane node full | Keep requests small; check `describe pod` |

---

## 13. Commands and debugging reference

Every command used in this project, with what it does. Run in Windows PowerShell with `$env:KUBECONFIG` set.

### 13.1 Connection and permissions

- `$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"`: selects the Omni cluster config for this terminal.
- `kubectl config current-context`: prints active cluster (`my-omni-student-mohamed-bya`).
- `kubectl config get-contexts` / `use-context <name>`: list or switch contexts.
- `kubectl get nodes`: lists nodes (first call triggers browser OIDC login).
- `kubectl oidc-login clean`: clears cached login token after auth errors.
- `kubectl auth can-i create customresourcedefinitions`: verifies cluster-admin level.
- `kubectl cluster-info`: prints API server URL.

### 13.2 Capacity

- `kubectl describe node | Select-String -Pattern "Allocated resources:" -Context 0,10`: pod resource reservations.
- `kubectl get storageclass`: lists storage classes (`local-path` default).
- `kubectl top nodes`: fails here (no Metrics API).
- `kubectl get nodes -o custom-columns=NAME:.metadata.name,CPU:.status.capacity.cpu,MEMORY:.status.capacity.memory,DISK:.status.capacity.ephemeral-storage,ALLOC_CPU:.status.allocatable.cpu,ALLOC_MEM:.status.allocatable.memory`: node capacity vs allocatable.
- Prometheus queries:
  - `sum(rate(container_cpu_usage_seconds_total{id="/"}[5m]))`: node cores in use.
  - `container_memory_working_set_bytes{id="/"} / 1024 / 1024 / 1024`: node RAM in GiB.
  - `topk(5, sum by (namespace, pod) (rate(container_cpu_usage_seconds_total{container!=""}[5m])))`: 5 busiest pods.
  - `process_resident_memory_bytes{namespace="demo-app"} / 1024 / 1024`: app RSS in MiB.
  - `deriv(process_resident_memory_bytes{namespace="demo-app"}[5m]) * 60 / 1024 / 1024`: leak slope in MiB/min.

### 13.3 Looking at workloads

- `kubectl get namespaces` / `kubectl get pods -A` / `kubectl -n <ns> get pods [-w]`
- `kubectl -n demo-app get rollout,deploy,pods,analysistemplate,analysisrun`
- `kubectl -n demo-app describe rollout demo-app` / `describe analysisrun`
- `kubectl kustomize <folder>`: renders Kustomize overlay locally.
- `kubectl -n <ns> port-forward svc/<name> 8081:80` + `curl.exe http://localhost:8081/`
- `kubectl -n demo-app get jobs` / `logs job/demo-app-migrate-contract`
- `kubectl -n demo-app exec deploy/postgres -- psql -U demo -d demo -c "SELECT * FROM items ORDER BY id;"`
- `kubectl -n demo-app exec <pod> -- sh -c "cat /sys/fs/cgroup/memory.current /sys/fs/cgroup/memory.max; echo ---; cat /sys/fs/cgroup/memory.events"`: exact cgroup v2 memory vs `128Mi` limit.

### 13.4 Debugging a pod

- `kubectl -n <ns> describe pod <pod>` / `logs <pod> [--previous|-f|--since-time="<UTC>" --timestamps]`
- `kubectl -n <ns> logs -l <label> --prefix --tail=-1`: checks ALL matching replicas (default `-l` tail is 10).
- `kubectl -n <ns> describe pods -l <label> | Select-String -Pattern "Name:|Restart Count:|Last State:" -Context 0,7`: reveals `OOMKilled` (137) vs clean `Completed` (0).
- `kubectl -n <ns> get events --sort-by=.lastTimestamp`

### 13.5 Argo CD and Prometheus

- `kubectl -n argocd get pods` / `get applications` / `get applicationsets`
- `kubectl -n argocd get secrets -l argocd.argoproj.io/secret-type=cluster` / `describe secret cluster-prod` (names & sizes only)
- `kubectl -n argocd annotate application <name> argocd.argoproj.io/refresh=hard --overwrite`
- `kubectl -n argocd patch application demo-app-dev --type merge --patch-file <file>`: manual sync (for hook-only commits).
- `kubectl -n monitoring port-forward svc/prometheus-server 9090:80` / `kubectl -n argocd port-forward svc/argocd-server 8080:443`
- Reset forgotten Argo CD admin password:
  ```powershell
  '[{"op":"remove","path":"/data/admin.password"},{"op":"remove","path":"/data/admin.passwordMtime"}]' | Set-Content patch.json -Encoding ascii
  kubectl -n argocd patch secret argocd-secret --type json --patch-file patch.json
  kubectl -n argocd delete secret argocd-initial-admin-secret
  kubectl -n argocd rollout restart deployment argocd-server
  ```

### 13.6 Git

`git status` Â· `git branch --show-current` Â· `git rev-parse --show-toplevel` Â· `git remote -v` Â· `git add .` Â· `git commit -m "..."` Â· `git push [-u origin <branch>]` Â· `git pull` Â· `git log --oneline -5` Â· `git show --stat HEAD` Â· `git ls-files` Â· `git mv <old> <new>` Â· `git reset --hard HEAD~1` (local only)

### 13.7 CI (GitHub Actions)

`demo-app` Actions summary prints `ghcr.io/med23b/demo-app@sha256:...`. Platform PR checks (`verify-pr.yml`): `render-manifests`, `image-signature`, `promotion-gate`.

### 13.8 Signing (cosign)

`cosign version` Â· `cosign verify <image>@sha256:<digest> --certificate-identity-regexp "https://github.com/Med23B/demo-app/.*" --certificate-oidc-issuer https://token.actions.githubusercontent.com` Â· `cosign tree <image>@sha256:<digest>`

### 13.9 Helm and vcluster

`helm version` Â· `helm list -A` Â· `helm -n vcluster-prod status prod` Â· `kubectl -n vcluster-prod get pods -o custom-columns=NAME:.metadata.name,IMAGE:.spec.containers[*].image` Â· `kubectl -n vcluster-prod get pvc`

### 13.10 App development

`npm install` Â· `npm ci` Â· `npm test` Â· `node server.js` Â· `curl.exe http://localhost:8080/` Â· `curl.exe -X POST http://localhost:8080/items -H "Content-Type: application/json" -d '{\"name\":\"alpha\"}'`

### 13.11 Symptom â†’ first command

- `401` / `x509 localhost:8080` â†’ set `KUBECONFIG`, check context, `oidc-login clean`.
- Pushed change missing â†’ compare `git rev-parse HEAD` vs `status.sync.revision`, `refresh=hard`.
- `OutOfSync`/`Unknown` â†’ `describe application`, repo-server logs.
- `Synced` but hook Job absent â†’ manual sync patch-file.
- `Pending` â†’ `describe pod` + 13.12.
- `ImagePullBackOff` â†’ GHCR package public + valid digest.
- `CrashLoopBackOff` â†’ `logs --previous`.
- CoreDNS â†’ `logs -l k8s-app=kube-dns --prefix --tail=-1` + Corefile + `svc,endpoints` + `networkpolicy -A`.
- Memory leak vs limit â†’ `/sys/fs/cgroup/memory.current` vs `memory.max` + `process_resident_memory_bytes`.

### 13.12 Resource check routine & snapshot log

```powershell
$env:KUBECONFIG = "$HOME\.kube\cloudops.yaml"
kubectl config current-context
kubectl describe node | Select-String -Pattern "Allocated resources:|Non-terminated Pods:" -Context 0,40
```

| Date | CPU requests | Memory requests | CPU limits | Memory limits | Ephemeral storage | Note |
|------|--------------|-----------------|------------|---------------|-------------------|------|
| 2026-11-26 | 945m (48%) | 2000Mi (27%) | 0 | 1620Mi (22%) | â€” | Before vcluster; podinfo scaled to 1 |
| 2026-11-30 | 1415m (72%) | 2832Mi (39%) | 1200m (61%) | 7294Mi (100%) | â€” | vcluster, Kyverno, Prometheus, Rollouts installed |
| 2026-12-21 | 1425m (73%) | 2848Mi (39%) | 1200m (61%) | 7326Mi (101%) | â€” | Load generator added (+10m CPU) |
| **2026-12-25** | **1525m (78%)** | **3040Mi (41%)** | **1200m (61%)** | **7838Mi (108%)** | **2Gi (5%) / 11Gi (32%)** | Postgres + 2 dev replicas + canary headroom; ~425m CPU free, ~4.3Gi mem free (108% is limit overcommit) |

### 13.13 Health check routine

1. `kubectl get nodes`
2. `kubectl -n argocd get applications`
3. `kubectl get pods -A | Select-String -NotMatch "Running|Completed"`
4. Capacity (section 13.12)
5. Prometheus `sum(rate(http_requests_total{namespace="demo-app"}[5m]))` (~5/s)
6. GitHub Actions, Renovate PRs/dashboard, `PLATFORM_REPO_TOKEN` expiry (~2027-02-23)
7. Kyverno: `prod-policies` Synced/Healthy, 4 pods 1/1 (reports-controller caveat 11.15), dry-run tests (11.12)
8. Dev DB: `postgres` pod Running, contract Job Complete, `SELECT count(*) FROM items;`

---

## 14. Reuse checklist

1. Cluster access, kubeconfig, kubelogin, `can-i` checks.
2. Argo CD + GitOps repo (`apps/`, `argocd/`).
3. App repo with tests, Dockerfile, CI building by digest (lowercase, public GHCR).
4. Scoped PAT for CI â†’ PRs; keyless cosign + SLSA provenance; SHA-pinned actions.
5. Second environment (vcluster) + ApplicationSet + Kyverno admission policy in Git.
6. Argo Rollouts canary + Prometheus `AnalysisTemplate` + load generator.
7. PR promotion gates (`verify-pr.yml` + `protect-main`) + Renovate auto-merge policy.
8. Expand/contract DB migration hooks with idempotent SQL.

---

## 15. Decisions log

| Decision | Choice | Why |
|----------|--------|-----|
| How a new tag reaches Git | PR opened by CI | Review point + hook for gates, no extra tool |
| Image reference | Digest, not tag | Tags can move; digests pin exact bytes |
| Cross-repo auth | Fine-grained PAT (single repo) | Narrow scope (GitHub App is better long-term) |
| Second environment | vcluster in existing cluster | Single-node lab |
| Canary vs blue/green | Canary | Assignment asks for canary; fits tighter CPU than full second copy |
| Canary location | `dev` (host cluster); `prod` stays `Deployment` | Rollouts & Prometheus already on host; CPU at 78% |
| Postgres location | `dev` only | Rollouts only on host; prod Kyverno `required: true` rejects `postgres:16-alpine` |
| PR gate `kyverno apply` | Deferred; `cosign verify` matches policy offline | Keyless `ImageValidatingPolicy` evaluation in CI was unverified; broken required job blocks all CI PRs; Kyverno re-enforces at admission |
| Renovate auto-merge | npm patch/minor after `test` + 3d; actions/Dockerfile/majors manual | Balances maintenance speed vs supply-chain/breakage risk |
| Renovate on `demo-app` digests | Disabled in platform repo via `matchPackageNames` | Digests promoted by CI/PR only; keeps `curlimages/curl` tracked |
| Helm charts in Renovate | Not tracked (manual updates) | Prometheus, Kyverno, vcluster installed by hand, not in Git |
| Expand/contract ordering | Expand `PreSync`, contract `PostSync`; contract PR removes expand hook | Expand backward compatible; drop only after rollout; prevents re-run after `name` dropped |
| Contract SQL style | Single-quoted `DO '...'` with doubled quotes, no `$$` | `$$` collapsed to `$` during manifest processing and broke psql |

---

## 16. Changelog

| Date | Change |
|------|--------|
| 2026-11-25 | Steps 1â€“9 complete: cluster, Argo CD, `demo-app`, CI, cosign keyless + provenance, Renovate action pinning, section 13, tracker 4/11 |
| 2026-11-26 | Initial admin secret staleness, Omni All-Pods caveat, vcluster `prod` installed (0.38.0, k8s 1.36.6), key-exposure rotation (11.5), cluster registration (11.6) |
| 2026-11-29 | R1 done: base+overlays, ApplicationSet dev/prod, cert-name fix (11.7â€“11.10); tracker 6/11 |
| 2026-11-30 | R1 follow-ups (`preserveResourcesOnDeletion`, CI sed dev); Kyverno installed; Prometheus + Rollouts hand-installed; R5b tested denied/admitted/denied; policy into Git (`prod-policies`); canary decision |
| 2026-12-01 | Added resource check routine and snapshot log (section 13.12) |
| 2026-12-21 | Health check; `loadgen` (11.14); reports-controller 226 restarts analysed (11.15); full CoreDNS check clean (both host replicas + vcluster); ~6M-request log check |
| 2026-12-21 | R6 done: `Rollout` + `AnalysisTemplate` in `dev`, `prod` stays `Deployment`; `ERROR_RATE="0.2"` auto-aborted in ~2m 31s (`demo-app-866b68cc64-2-2`) (section 11.16); tracker 8/11 |
| 2026-12-24 | R4 done: `verify-pr.yml` (`promotion-checks`) + ruleset `protect-main`; PR #20 unsigned blocked / signed merged; devâ†’prod demo (`0b0588c` â†’ `96f55909...`) (section 11.17) |
| 2026-12-25 | R8 done: `demo-app/renovate.json` auto-merge policy; platform repo disables `ghcr.io/med23b/demo-app` and includes `helpers:pinGitHubActionDigests`; chart scope limit noted (section 11.18) |
| 2026-12-25 | R7 in progress: Postgres dev-only; expand PR #29 (manual sync after hook-only skip); v3 canary `AnalysisRun demo-app-5d6959c655-8-2 Successful`; `zeta` NULL backfilled (v2 dual-write skipped, documented); measured capacity 78% CPU / 41% mem |
| 2026-12-27 | R7 done: contract PostSync Job fixed (`DO '...'` single quotes); `demo-app-migrate-contract Complete`; final schema `items(id, display_name)` with 6 rows; minimal tracker **11 / 11 done** (section 11.19) |
| 2026-12-28 | Step 15 done: slow memory leak (`LEAK_BYTES_PER_REQUEST="32768"`, PR #34); `AnalysisRun demo-app-5c5c6b49d6-10-2` passed `[1, 1, 1]` and promoted leak to 100%; ~`+5 MiB/min` sawtooth to `OOMKilled` (exit `137`) on `qbnpx` (21m 33s) and `dh9vc` (20m 50s); RSS vs cgroup v2 ~58 MiB gap documented; screenshots embedded (section 11.20) |
| 2026-12-28 | Rebuilt unabridged chronological runbook preserving all original configs, scripts, explanations, and troubleshooting rows alongside all newer evolved configs |

---

## 17. Remaining work

- **Cleanup after Step 15 (done on disk):** `LEAK_BYTES_PER_REQUEST` is reverted to `"0"` in `apps/demo-app/overlays/dev/rollout.yaml` (confirm PR merged & synced in Argo CD). The `server.js` toggle can stay â€” default is `0` and `prod` never sets the env var.
- **Optional extras (not required):** DORA metrics (Git + Argo CD events), SBOM + block promotion on fixable critical vulnerabilities, Gateway API exact canary traffic splitting, or adding a `deriv(process_resident_memory_bytes[5m])` metric check to `analysis-template.yaml`.
- **Optional housekeeping:** confirm `demo-app-migrate-expand` Job deleted (`kubectl -n demo-app delete job demo-app-migrate-expand`), delete merged branches (`feat/dev-migrate-expand`, `feat/dev-migrate-contract`, `fix/contract-dollar-quote`, `feat/dev-leak-toggle`), tick Renovate dashboard refresh boxes (`demo-app` #4, platform #7), and paste exact Prometheus 500 `increase()` count for the 20% error rate experiment.
- **Before committing the runbook to GitHub:** copy the two embedded PNGs into `docs/evidence/` and swap the artifact image paths to `./evidence/rss-canary.png` and `./evidence/rss-oomkilled.png` so they render for every reader.

