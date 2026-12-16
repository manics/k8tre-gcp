terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.10"
    }

    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.4"
    }
  }

  required_version = ">= 1.13.0"
}

data "google_project" "current" {
  project_id = var.project_id
}

locals {
  is_selfsigned     = var.mode == "selfsigned" ? 1 : 0
  is_lego           = var.mode == "lego" ? 1 : 0
  account_secret_id = "${var.tls_secret_id}-acme-account-${var.acme_server}"
  ksa_principal     = "principal://iam.googleapis.com/projects/${data.google_project.current.number}/locations/global/workloadIdentityPools/${var.project_id}.svc.id.goog/subject/ns/${var.k8s_namespace}/sa/${var.k8s_service_account}"
}

######################################################################
# Gateway TLS Secret (GCP Secret Manager)
# Synced into GKE gateway/gw-tls and cert-manager/gateway-tls-ca via ExternalSecret.

resource "google_secret_manager_secret" "gateway_tls" {
  secret_id = var.tls_secret_id

  replication {
    auto {}
  }

  labels = {
    managed-by = "k8tre-gcp"
    component  = "gateway-tls"
  }
}

######################################################################
# Mode 1: Self-signed wildcard certificate (dev / nip.io)

resource "tls_private_key" "selfsigned" {
  count       = local.is_selfsigned
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "selfsigned" {
  count           = local.is_selfsigned
  private_key_pem = tls_private_key.selfsigned[0].private_key_pem

  # Mark as CA so trust-manager / OpenSSL 3 accepts it in k8tre-ca-bundle
  is_ca_certificate = true

  early_renewal_hours   = 240
  validity_period_hours = 750

  subject {
    common_name  = "*.${var.dns_domain}"
    organization = var.organisation
  }

  dns_names = ["*.${var.dns_domain}", var.dns_domain]

  allowed_uses = [
    "cert_signing",
    "key_encipherment",
    "digital_signature",
    "server_auth",
  ]
}

resource "google_secret_manager_secret_version" "selfsigned" {
  count  = local.is_selfsigned
  secret = google_secret_manager_secret.gateway_tls.id

  secret_data = jsonencode({
    "tls.crt" = tls_self_signed_cert.selfsigned[0].cert_pem
    "tls.key" = tls_private_key.selfsigned[0].private_key_pem
    "ca.crt"  = tls_self_signed_cert.selfsigned[0].cert_pem
  })
}

######################################################################
# Mode 2: Google Trust Services ACME DNS-PERSIST-01 via CronJob on k8tre-dev-argocd
# Uses direct Kubernetes ServiceAccount IAM bindings via GKE Workload Identity Federation.

resource "google_secret_manager_secret" "acme_account" {
  count     = local.is_lego
  secret_id = local.account_secret_id

  replication {
    auto {}
  }

  labels = {
    managed-by = "k8tre-gcp"
    component  = "lego-cert-sync"
  }
}

resource "google_project_iam_member" "lego_sync_publicca" {
  count   = local.is_lego
  project = var.project_id
  role    = "roles/publicca.externalAccountKeyCreator"
  member  = local.ksa_principal
}

resource "google_secret_manager_secret_iam_member" "tls_accessor" {
  count     = local.is_lego
  project   = var.project_id
  secret_id = google_secret_manager_secret.gateway_tls.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = local.ksa_principal
}

resource "google_secret_manager_secret_iam_member" "tls_writer" {
  count     = local.is_lego
  project   = var.project_id
  secret_id = google_secret_manager_secret.gateway_tls.secret_id
  role      = "roles/secretmanager.secretVersionAdder"
  member    = local.ksa_principal
}

resource "google_secret_manager_secret_iam_member" "account_accessor" {
  count     = local.is_lego
  project   = var.project_id
  secret_id = google_secret_manager_secret.acme_account[0].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = local.ksa_principal
}

resource "google_secret_manager_secret_iam_member" "account_writer" {
  count     = local.is_lego
  project   = var.project_id
  secret_id = google_secret_manager_secret.acme_account[0].secret_id
  role      = "roles/secretmanager.secretVersionAdder"
  member    = local.ksa_principal
}
