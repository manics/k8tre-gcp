variable "deployment_stage" {
  type        = number
  default     = 3
  description = <<EOT
  Multi-stage deployment step.
  This is necessary because Terraform needs to resolve some resources before
  running, but those resources may not exist yet.
  For the first deployment you must step through these starting at
  '-var deployment_stage=0', then '-var deployment_stage=1'.
  Future deployments can use the highest number (default).
  EOT
  validation {
    condition     = var.deployment_stage >= 0 && var.deployment_stage <= 3
    error_message = "deployment_stage must be one of [0, 1, 2, 3]"
  }
}

variable "name" {
  type        = string
  description = "Name used for most resources"
  default     = "k8tre-dev"
}

variable "google_project" {
  type        = string
  description = "GCP project ID"
}

variable "tfstate_bucket" {
  type = string
  # Generate a unique bucket name, e.g. `k8tre-tfstate-$(openssl rand -hex 8)`
  default     = "k8tre-tfstate-0123456789abcdef"
  description = "GCS bucket name for storing OpenTofu/Terraform state"
}

variable "region" {
  type        = string
  description = "GCP region"
  default     = "europe-west2"
}

variable "zone" {
  type        = string
  description = "Primary GCP zone (used when number_availability_zones = 1)"
  default     = "europe-west2-a"
}

variable "public_subnets" {
  type        = list(string)
  description = "Public subnet CIDRs to create"
  default = [
    "10.0.1.0/24", "10.0.2.0/24",
  ]
}

variable "private_subnets" {
  type        = list(string)
  description = "Private subnet CIDRs to create"
  default = [
    "10.0.64.0/18", "10.0.128.0/18",
  ]
}

variable "number_availability_zones" {
  type        = number
  default     = 1
  description = <<-EOT
  Number of availability zones to use for GKE (1 = zonal cluster in var.zone, 2-3 = regional cluster).
  Standard Persistent Disks (pd-balanced) are zonal, so defaulting to 1 zone avoids cross-zone
  volume scheduling constraints and regional GKE control plane management fees.
  EOT
  validation {
    condition     = var.number_availability_zones >= 1 && var.number_availability_zones <= 3
    error_message = "number_availability_zones must be between 1 and 3"
  }
}

variable "allowed_cidrs" {
  type        = list(string)
  description = "CIDRs allowed to access K8TRE ('myip' is dynamically replaced by your current IP)"
  default     = ["myip"]
}

variable "additional_admin_principals" {
  type        = map(string)
  description = "Additional GKE admin principals"
  default     = {}
}

variable "enable_github_oidc" {
  type        = bool
  description = "Create GitHub OIDC Workload Identity Pool"
  default     = false
}

variable "rwo_disk_type" {
  type        = string
  default     = "pd-balanced"
  description = "GCE Persistent Disk type for the rwo-default StorageClass (also backs the in-cluster NFS server when enable_filestore_rwx is false). Use 'pd-standard' for lower-cost HDD storage."
  validation {
    condition     = contains(["pd-standard", "pd-balanced", "pd-ssd", "pd-extreme"], var.rwo_disk_type)
    error_message = "rwo_disk_type must be one of [pd-standard, pd-balanced, pd-ssd, pd-extreme]"
  }
}

variable "enable_filestore_rwx" {
  type        = bool
  default     = false
  description = <<-EOT
    Use GCP Filestore CSI dynamic provisioning for the rwx-default StorageClass (large-scale production, expensive).
    When false (default), deploys an in-cluster NFS server provisioner backed by a GCE Persistent Disk (suitable for dev and small production).
  EOT
}

variable "rwx_filestore_tier" {
  type        = string
  default     = "enterprise"
  description = <<-EOT
    Filestore CSI tier when enable_filestore_rwx is true (standard, premium, zonal, regional, enterprise).
    'enterprise' enables Filestore Multishares to dynamically share one Filestore instance across up to 80 PVCs.
  EOT
  validation {
    condition     = contains(["standard", "premium", "zonal", "regional", "enterprise"], var.rwx_filestore_tier)
    error_message = "rwx_filestore_tier must be one of [standard, premium, zonal, regional, enterprise]"
  }
}

variable "rwx_nfs_disk_size_gb" {
  type        = number
  default     = 100
  description = "Size in GB of the GCE Persistent Disk backing the in-cluster NFS server when enable_filestore_rwx is false"
}

variable "require_outbound_proxy" {
  type        = bool
  description = "Block default egress at the VPC level, deploy Squid proxy"
  default     = false
}

variable "outbound_proxy_cidrs" {
  type        = list(string)
  description = "Traffic for these CIDRs will be directed through the proxy"
  default     = ["0.0.0.0/0"]
}

variable "default_outbound_proxy_allowed_domains" {
  type        = list(string)
  description = <<-EOT
    Allow outgoing http/https to these domains by default.
    Prefix with '.' to include subdomains
    EOT
  default = [
    ".googleapis.com",
    ".pki.goog",
    ".gcr.io",
    ".pkg.dev",
    # https://docs.docker.com/desktop/setup/allow-list/
    ".docker.com",
    ".docker.io",
    ".ghcr.io",
    ".quay.io",
    ".k8s.io",
    ".registry.k8s.io",
    # Mostly related to K8s manifests and Helm charts, ordered by TLD
    ".external-secrets.io",
    ".charts.external-secrets.io",
    ".codecentric.github.io",
    ".jupyterhub.github.io",
    ".kubernetes.github.io",
    ".kubernetes-sigs.github.io",
    ".lsc-sde.github.io",
    ".github.com",
    ".pkg-containers.githubusercontent.com",
    ".raw.githubusercontent.com",
    ".release-assets.githubusercontent.com",
    ".dl.gitea.com",
    ".charts.jetstack.io",
    ".hub.jupyter.org",
    ".www.manicstreetpreacher.co.uk",
    # Probably runtime of something during installation?
    ".dl-cdn.alpinelinux.org",
  ]
}

variable "additional_outbound_proxy_allowed_domains" {
  type        = list(string)
  description = "Allow outgoing http/https to these domains in addition to default_outbound_proxy_allowed_domains"
  default     = []
}

variable "dns_domain" {
  type        = string
  default     = "k8tre.internal"
  description = "DNS domain"
}

variable "create_public_zone" {
  type        = bool
  default     = false
  description = "Create public DNS zone"
}

variable "gateway_tls_mode" {
  type        = string
  default     = "selfsigned"
  description = <<-EOT
  How to populate the gateway TLS secret in GCP Secret Manager (synced to gateway/gw-tls by External Secrets):
  - "selfsigned": OpenTofu generates a self-signed wildcard certificate (for dev / nip.io)
  - "lego": Deploys a CronJob on k8tre-dev-argocd using lego with Google Trust Services DNS-PERSIST-01
  EOT
  validation {
    condition     = contains(["selfsigned", "lego"], var.gateway_tls_mode)
    error_message = "gateway_tls_mode must be 'selfsigned' or 'lego'"
  }
}

variable "lego_acme_email" {
  type        = string
  default     = ""
  description = "Contact email for Google Trust Services ACME registration (required when gateway_tls_mode = 'lego')"
}

variable "lego_acme_server" {
  type        = string
  default     = "googletrust-staging"
  description = "ACME server shortcode for lego ('googletrust-staging' for testing, 'googletrust' for production)"
  validation {
    condition     = contains(["googletrust-staging", "googletrust"], var.lego_acme_server)
    error_message = "lego_acme_server must be 'googletrust-staging' or 'googletrust'"
  }
}

variable "lego_cert_sync_image" {
  type        = string
  default     = "ghcr.io/manics/lego-cert-sync-image:0.0.2"
  description = "Container image for the lego-cert-sync CronJob (used when gateway_tls_mode = 'lego')"
}

variable "k8tre_cluster_labels" {
  type = map(string)
  default = {
    environment  = "dev"
    secret-store = "gcp"
    vendor       = "gcp"
    skip-metallb = "true"
    external-dns = "gcp"
    # These are automatically set from other variables:
    # cluster-name
    # external-domain
    # region
  }
  description = "Argocd labels applied to K8TRE cluster"
}

variable "k8tre_cluster_label_overrides" {
  type        = map(string)
  default     = {}
  description = "Additional labels merged with k8tre_cluster_labels and applied to K8TRE cluster"
}

variable "cilium_version" {
  type        = string
  default     = "1.20.4"
  description = "OSS Cilium Helm chart version installed on the K8TRE workload cluster"
}

variable "argocd_version" {
  type        = string
  default     = "9.4.15"
  description = "ArgoCD Helm chart version"
}

variable "install_k8tre" {
  type        = bool
  default     = true
  description = "Install K8TRE root app-of-apps"
}

variable "k8tre_github_repo" {
  type        = string
  default     = "k8tre/k8tre"
  description = "K8TRE GitHub organisation and repository to install"
}

variable "k8tre_github_ref" {
  type        = string
  default     = "main"
  description = "K8TRE git ref (commit/branch/tag)"
}

variable "additional_k8s_manifests" {
  type        = list(string)
  default     = []
  description = "List of paths to additional K8s manifests (one per file, multidoc YAML files are not supported)"
}
