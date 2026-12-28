# Minor: Runtime Security

Shared GitOps configuration for the group's **Runtime Security** minor using **Falco (`modern_ebpf`)** and **Falcosidekick** (Discord alerts) in **detect-only** mode. Each team member deploys it onto their own cluster via their own Argo CD `Application`.

## Structure

- [`values/falco.yaml`](values/falco.yaml) — Shared Falco + Falcosidekick Helm values (Talos/containerd `modern_ebpf`, optional Discord webhook secret).
- [`values/rules.yaml`](values/rules.yaml) — Custom detection rules (4 categories) and noise-tuning allowlists/exceptions.
- [`tests/trigger-detections.sh`](tests/trigger-detections.sh) — Triggers all detection rules from an ephemeral test pod.
- [`tests/evasion-experiments.sh`](tests/evasion-experiments.sh) — Runs harmless evasion tests for the failure experiment.

## Discord Webhook Secret (Keep Out of Git)

Create the secret in the `minor-runtime-security` namespace on your cluster (never commit the webhook URL):

```bash
kubectl create namespace minor-runtime-security --dry-run=client -o yaml | kubectl apply -f -
kubectl label namespace minor-runtime-security pod-security.kubernetes.io/enforce=privileged --overwrite
kubectl create secret generic falco-discord-webhook \
  --namespace minor-runtime-security \
  --from-literal=DISCORD_WEBHOOKURL="https://discord.com/api/webhooks/YOUR_ID/YOUR_TOKEN" \
  --dry-run=client -o yaml | kubectl apply -f -
```

## Deploying on Mohamed's Cluster

Point an Argo CD `Application` in your own Argo CD setup to the shared values file (without editing `matteo/`):

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: minor-runtime-security
  namespace: argocd
  labels:
    topic: minor
spec:
  project: default
  sources:
    - repoURL: https://falcosecurity.github.io/charts
      chart: falco
      targetRevision: 9.2.2
      helm:
        releaseName: falco
        valueFiles:
          - $values/minor/values/falco.yaml
          - $values/minor/values/rules.yaml
    - repoURL: https://github.com/Cloud-Operations-UCLL/cloud-operations-2627-evaluation-groups-group-9.git
      targetRevision: main
      ref: values
  destination:
    server: https://kubernetes.default.svc
    namespace: minor-runtime-security
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    managedNamespaceMetadata:
      labels:
        pod-security.kubernetes.io/enforce: privileged
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
```

## Verification & Experiments

```bash
chmod +x minor/tests/trigger-detections.sh minor/tests/evasion-experiments.sh

# verify all detection rules fire to Discord
./minor/tests/trigger-detections.sh

# run failure experiment (rule evasion tests)
./minor/tests/evasion-experiments.sh

# inspect live Falco alerts and tune noisy processes in minor/values/rules.yaml
kubectl -n minor-runtime-security logs -l app.kubernetes.io/name=falco -f
```
