variable "project_id" {
  type        = string
  description = "GCP Project ID"
}

variable "dns_domain" {
  type        = string
  description = "Base DNS domain (issues wildcard *.<dns_domain> and <dns_domain>)"
}

variable "mode" {
  type        = string
  default     = "selfsigned"
  description = "Certificate provisioning mode: 'selfsigned' or 'lego' (Google Trust Services DNS-PERSIST-01)"
  validation {
    condition     = contains(["selfsigned", "lego"], var.mode)
    error_message = "mode must be 'selfsigned' or 'lego'"
  }
}

variable "organisation" {
  type        = string
  default     = "K8TRE"
  description = "Organization name for self-signed certificate subject"
}

variable "tls_secret_id" {
  type        = string
  default     = "gateway-tls"
  description = "GCP Secret Manager secret ID storing gateway {\"tls.crt\", \"tls.key\"}"
}

variable "acme_server" {
  type        = string
  default     = "googletrust-staging"
  description = "ACME server shortcode for lego ('googletrust-staging' or 'googletrust')"
  validation {
    condition     = contains(["googletrust-staging", "googletrust"], var.acme_server)
    error_message = "acme_server must be 'googletrust-staging' or 'googletrust'"
  }
}

variable "k8s_namespace" {
  type        = string
  default     = "cert-sync"
  description = "Kubernetes namespace on the management cluster running the lego CronJob"
}

variable "k8s_service_account" {
  type        = string
  default     = "lego-cert-sync"
  description = "Kubernetes ServiceAccount name bound via Workload Identity Federation"
}
