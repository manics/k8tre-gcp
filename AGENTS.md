# K8TRE GCP Infrastructure Agent Guide

## Repository Structure

- Root Terraform/OpenTofu configuration (`main.tf`, `services.tf`, `apps.tf`, `provider.tf`, `variables.tf`, `outputs.tf`) — VPC, Cloud NAT, Private Google Access, Cloud KMS, GCS buckets, GKE clusters, OSS Cilium, storage classes, and Argo CD.
- `bootstrap/` — Creates the GCS bucket for remote Terraform/OpenTofu state.
- `k8tre-gke/` — GKE cluster module:
  - `gke-cluster.tf` — GKE cluster & node pool (`enable_oss_cilium = true` switches to `LEGACY_DATAPATH` + Cilium node taint; otherwise GKE Dataplane V2 `ADVANCED_DATAPATH`).
  - `serviceaccounts.tf` — Direct Kubernetes ServiceAccount IAM bindings via GKE Workload Identity Federation.
  - `storage.tf` — GCS Fuse CSI Workload Identity bindings.
  - `security-groups.tf` — VPC firewall rules (internal traffic, IAP SSH, GCP health checks).
  - `k8s-access.tf` — GKE admin and Argo CD cross-cluster access service accounts.
- `certificate/` — Manages GCP Secret Manager secret `gateway-tls` (`{"tls.crt", "tls.key"}`) in two modes (`var.gateway_tls_mode`):
  - `"selfsigned"` (default): ECDSA self-signed wildcard CA cert (`is_ca_certificate = true`) for dev/`nip.io`.
  - `"lego"`: Server-scoped ACME account secret (`gateway-tls-acme-account-<server>`) and direct KSA Workload Identity Federation IAM bindings for the weekly `cert-sync/lego-cert-sync` `CronJob` deployed on `k8tre-dev-argocd` in `apps.tf` (running `ghcr.io/manics/lego-cert-sync-image` with Google Trust Services `DNS-PERSIST-01`).
- `dnsresolver/` — Private (and optional public) Cloud DNS zones, VPC DNS policy, and Active Directory SRV records.
- `transparent-proxy/` — Optional Squid outbound egress proxy VM (`var.require_outbound_proxy`).
- `../k8tre` — Companion GitOps repository deployed via Argo CD (`app_of_apps/root-app-of-apps.yaml`).

## Key Architecture & Conventions

- **Multi-stage deployment (`var.deployment_stage` `0` → `3`):**
  - `0`: VPC, Cloud DNS, KMS, static Gateway IP, `certificate` module, GKE control planes.
  - `1`: GKE worker node pools.
  - `2`: `grpcroutes` CRD, OSS Cilium Helm release, `rwo-default`/`rwx-default` storage classes, Argo CD + `cmp-plugin`, and cluster secret registration.
  - `3`: K8TRE root `app_of_apps/root-app-of-apps.yaml`.
- **OSS Cilium on GKE (`apps.tf`, `k8tre-gke/gke-cluster.tf`):**
  - GKE Dataplane V2 does not expose `cilium.io/v2` CRDs (`CiliumNetworkPolicy` / `CiliumClusterwideNetworkPolicy`), so `module.k8tre-gke` sets `enable_oss_cilium = true` (`LEGACY_DATAPATH` + `node.cilium.io/agent-not-ready=true:NO_EXECUTE` taint) and installs OSS Cilium via Helm (`kubeProxyReplacement = true`, `bpf.hostLegacyRouting = true`, `gatewayAPI.enabled = true`, `rollOutCiliumPods = true`, `operator.rollOutPods = true`).
  - `kubernetes_manifest.gateway_api_grpcroute_crd` installs `grpcroutes.gateway.networking.k8s.io` (missing from GKE `CHANNEL_STANDARD`, required by Cilium's Gateway controller); the empty `status` key from upstream CRD YAML must be stripped for `kubernetes_manifest`.
- **Single Cilium L4 LoadBalancer (`STANDARD` tier):**
  - `google_compute_address.gateway` reserves a regional `STANDARD` static IP protected with `lifecycle { prevent_destroy = true }` (follow the `tofu state rm` / `tofu import` comments in `services.tf` when redeploying while keeping the IP).
  - `apps.tf` passes `gateway-ip-name` (`google_compute_address.gateway.name`) as a cluster secret label (consumed via `networking.gke.io/load-balancer-ip-addresses`) and `gateway-allowed-cidrs` as an annotation formatted as an unquoted YAML flow sequence (`[cidr1,cidr2]`). Because CIDRs contain `/`, `cmp-plugin` uses `|` as the `sed` delimiter for `GATEWAY_ALLOWED_CIDRS`.
- **Argo CD `cmp-plugin` (`apps.tf`):**
  - Any new `${VAR}` placeholder referenced by `../k8tre/appsets/` must be added to both `kubernetes_secret_v1.argocd-cluster-k8tre-dev` (labels or annotations) and `kubernetes_config_map_v1.cmp_plugin`'s `sed` script.
  - Because `plugin.yaml` is mounted via `subPath`, **`argocd-repo-server` must be restarted** after updating `cmp-plugin`.
- **Direct KSA Workload Identity (`k8tre-gke/serviceaccounts.tf`):**
  - Uses direct Kubernetes ServiceAccount IAM bindings (`principal://iam.googleapis.com/projects/<number>/locations/global/workloadIdentityPools/<project>.svc.id.goog/subject/ns/<ns>/sa/<sa>`) for `external-secrets/external-secrets` and `externaldns/externaldns-sa` — no GSA or KSA annotations required.
  - Always use `data.google_project.current.project_id` (not `.name`), and explicitly pass `project_id` on `data "google_project" "current"` (otherwise `.project_id` evaluates to `null`).
- **Variables:** Keep root `variables.tf` focused on settings operators are likely to change; keep module-internal defaults inside each module's `variables.tf`.
- **Optional GCP APIs (`services.tf`):** Keep `local.required_gcp_apis` conditional for optional features (`file.googleapis.com` for Filestore, `publicca.googleapis.com` for `gateway_tls_mode == "lego"`).
- **Documentation (`README.md`):** Write for new users describing how the repo works now — avoid meta-commentary about past changes, implementation details, or why something no longer needs to be edited.

## Linting, Validation & Safety

- This repository uses **OpenTofu (`tofu`)** consistently (both locally and in CI / `prek`). Only root modules (`.` and `bootstrap/`) track `.terraform.lock.hcl` (locked for `linux_amd64` and `darwin_arm64`); child modules do not commit lockfiles.
- Do **not** run `tofu apply` or mutating `gcloud` commands against live GCP environments unless explicitly requested by the user.
- Before committing, stage your changes and run `prek run` (or `pre-commit run`; use `-a` only for full-repo checks or when editing `.pre-commit-config.yaml`) and validate with `tofu`:

  ```sh
  prek run
  tofu validate   # run `tofu init -backend=false` first if needed
  ```

- `prek` runs `terraform_fmt`, `terraform_providers_lock` (auto-regenerates missing platform hashes for `linux_amd64`/`darwin_arm64`), `terraform_tflint`, `terraform_validate`, `prettier`, and `zizmor`:
  - Add `tflint-ignore` comments where it is the most pragmatic option rather than making low-value changes for every tflint warning.
  - Per `.github/zizmor.yml`, all third-party GitHub Actions outside `actions/*` must be pinned by full commit SHA.
- When editing shell scripts, also run `sh -n <script>`.
