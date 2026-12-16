# K8TRE GCP base infrastructure

Deploy GCP infrastructure using Terraform to support [K8TRE](https://github.com/k8tre/k8tre).

## Prerequisites

- Administrator access to a Google Cloud Platform project.
- Ideally you should have access to a domain name to setup a wildcard host, e.g. `*.k8tre.example.org`.

## First time

You must first create a GCS bucket to store the [OpenTofu/Terraform state file](https://opentofu.org/docs/language/state/).
Copy [`overrides.tfvars-example`](overrides.tfvars-example) to `overrides.tfvars` and set at least `google_project` and a globally unique `tfstate_bucket` (e.g. `k8tre-tfstate-$(openssl rand -hex 8)`):

```tf
google_project = "GCP-PROJECT-ID"
tfstate_bucket = "k8tre-tfstate-0123456789abcdef"
```

Activate your GCP credentials in your shell environment, then create the state bucket:

```sh
cd bootstrap
tofu init
tofu apply -var-file=../overrides.tfvars
cd ..
```

## Deploy Google Kubernetes Engine (GKE)

By default this will deploy two GKE clusters in a single zone (`var.zone`, configurable via `number_availability_zones`):

- `k8tre-dev-argocd` is where ArgoCD will run
- `k8tre-dev` is where K8TRE will be deployed

The clusters use the following networking, identity, and ingress capabilities:

- **OSS Cilium CNI on `k8tre-dev` (`LEGACY_DATAPATH` + Helm):** Self-managed Cilium (installed in stage 2 with `kubeProxyReplacement`, `bpf.hostLegacyRouting`, Gateway API, `grpcroutes` CRD, and Hubble Relay) provides `CiliumNetworkPolicy` and `CiliumClusterwideNetworkPolicy` CRD support, which GKE Dataplane V2 does not expose. `k8tre-dev-argocd` uses GKE Dataplane V2 (`ADVANCED_DATAPATH`).
- **Single Cilium L4 LoadBalancer (`STANDARD` tier):** `k8tre-dev` exposes a single `Gateway` (`internal-gateway`) backed by a regional `STANDARD`-tier static IP (`gateway_ip_address` output, protected with `prevent_destroy = true`) and `loadBalancerSourceRanges` enforced from `allowed_cidrs`. External wildcard DNS (`*.<dns_domain>` → `gateway_ip_address`) is managed externally.
- **Cloud DNS for GKE (`CLOUD_DNS`):** Native cluster DNS resolution with a VPC-attached private Cloud DNS zone managed by `external-dns`, keeping all intra-cluster pod-to-pod HTTPS traffic inside the cluster.
- **GKE Workload Identity:** Allows ArgoCD running in `k8tre-dev-argocd` to have admin access to `k8tre-dev`, and uses direct Kubernetes ServiceAccount IAM bindings for External DNS and External Secrets (plus GCS Fuse).

### Shared RWX Storage (`rwx-default`)

Two options are supported for the `rwx-default` `ReadWriteMany` StorageClass:

1. **In-cluster NFS provisioner (default, `enable_filestore_rwx = false`):** Deploys `nfs-server-provisioner` backed by a CMEK-encrypted GCE Persistent Disk (`rwo_disk_type`, default `pd-balanced`; `rwx_nfs_disk_size_gb`, default 100 GB). Suitable for development and small production deployments at minimal cost.
2. **GCP Filestore CSI dynamic provisioning (`enable_filestore_rwx = true`):** Uses `filestore.csi.storage.gke.io` with Filestore Multishares (`rwx_filestore_tier = "enterprise"` by default) for large-scale production deployments.

### Gateway TLS Certificates (`gateway-tls`)

Gateway TLS is terminated in Cilium (`gateway/gw-tls`) from GCP Secret Manager secret `gateway-tls` via `ExternalSecret` (and mirrored into `trust-manager`'s `k8tre-ca-bundle` so in-cluster pods trust it automatically). Two provisioning modes are supported via `gateway_tls_mode`:

1. **Self-signed (default, `gateway_tls_mode = "selfsigned"`):** Terraform generates an ECDSA self-signed wildcard CA certificate for `*.<dns_domain>` and stores it in `gateway-tls`. Suitable for development and `nip.io` testing.
2. **Google Trust Services `DNS-PERSIST-01` (`gateway_tls_mode = "lego"`):** Deploys a weekly Kubernetes `CronJob` (`cert-sync/lego-cert-sync`) on the `k8tre-dev-argocd` management cluster (running [`ghcr.io/manics/lego-cert-sync-image`](https://github.com/manics/lego-cert-sync-image) with direct KSA Workload Identity Federation) that issues and renews a wildcard certificate via `lego --dns-persist` and uploads it to `gateway-tls`. Defaults to `lego_acme_server = "googletrust-staging"` for testing; switch to `"googletrust"` for production.

### Configuration

Copy [`overrides.tfvars-example`](overrides.tfvars-example) to `overrides.tfvars` and edit the required settings:

- `google_project` and `tfstate_bucket`: GCP project ID and globally unique GCS state bucket name

- `region` and `zone`: GCP region and zone, e.g. `europe-west2` and `europe-west2-a`
- `number_availability_zones`: Defaults to `1` (single-zone GKE cluster) to avoid cross-zone `ReadWriteOnce` Persistent Disk affinity issues and reduce GKE control plane and node costs.
- `dns_domain`: The domain for K8TRE, e.g. `k8tre.example.org`
- `gateway_tls_mode`: Set to `"selfsigned"` (default, for dev/`nip.io`) or `"lego"` (Google Trust Services `DNS-PERSIST-01` via `CronJob` on `k8tre-dev-argocd`). When `"lego"`, also set `lego_acme_email` and `lego_acme_server` (`"googletrust-staging"` or `"googletrust"`).
- `enable_filestore_rwx`: Set to `true` only for large-scale production deployments requiring managed GCP Filestore.

### Run Terraform

Activate your GCP credentials in your shell environment.
Terraform must be applied in several stages.

Initialise OpenTofu providers and modules:

```sh
tofu init -var-file=overrides.tfvars
```

Deploy the GKE cluster control planes, VPC, Cloud DNS Private Zone, KMS keys, regional `STANDARD` static Gateway IP, and `gateway-tls` certificate setup:

```sh
terraform apply -var-file=overrides.tfvars -var deployment_stage=0
```

Point your external wildcard DNS record (`*.<dns_domain>`) at the `gateway_ip_address` output.

Deploy GKE compute node pools:

```sh
terraform apply -var-file=overrides.tfvars -var deployment_stage=1
```

Deploy OSS Cilium (with `grpcroutes` CRD), storage classes (`rwo-default` and `rwx-default`), ArgoCD, cluster registration, and (when `gateway_tls_mode = "lego"`) the `cert-sync/lego-cert-sync` `CronJob` on `k8tre-dev-argocd`:

```sh
terraform apply -var-file=overrides.tfvars -var deployment_stage=2
```

If you set `gateway_tls_mode = "lego"`, bootstrap the standing DNS record against `k8tre-dev-argocd`:

1. Trigger the first run (using the `lego_cert_sync_command` output) and inspect the logs to get the `_validation-persist.<dns_domain>` TXT record:
   ```sh
   kubectl create job -n cert-sync --from=cronjob/lego-cert-sync lego-cert-sync-bootstrap
   kubectl logs -n cert-sync job/lego-cert-sync-bootstrap -f
   ```
2. Publish that `_validation-persist.<dns_domain>` TXT record in your external DNS zone.
3. Trigger a second run to issue and upload the wildcard certificate to `gateway-tls` (the weekly `CronJob` handles renewals automatically thereafter):
   ```sh
   kubectl create job -n cert-sync --from=cronjob/lego-cert-sync lego-cert-sync-issue
   kubectl logs -n cert-sync job/lego-cert-sync-issue -f
   ```

Deploy K8TRE:

```sh
terraform apply -var-file=overrides.tfvars -var deployment_stage=3
```

### Kubernetes & ArgoCD access

`terraform apply` displays the `gcloud container clusters get-credentials ...` commands to create kubeconfig files for the `k8tre-dev` and `k8tre-dev-argocd` clusters.

For convenience you can run [`./argocd-portforward.sh`](argocd-portforward.sh) to start a port-forward to the ArgoCD web interface on `http://localhost:8080`.

#### Changing access IPs

Access to both the GKE control planes and the Cilium Gateway (`loadBalancerSourceRanges`) is locked down to the IPs specified in `allowed_cidrs`.
Terraform needs access to the cluster as part of it's planning step when you apply a change, so if you move to a new IP without first updating `allowed_cidrs` Terraform will fail.

If this happens manually update the IPs in the Google Cloud Console:

1. Go to `Kubernetes Engine > Clusters`
2. Click on cluster `k8tre-dev`, go to the `Details` tab, `Control Plane Networking` section, click on the pencil✎ icon.
3. Add an `Authorized networks` and `Save changes`
4. Repeat for cluster `k8tre-dev-argocd`

### Linting

When making changes to this repository run:

```sh
terraform validate
prek run -a
```

prek (or pre-commit) will run some autoformatters, and TFlint.
