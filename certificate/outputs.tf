output "tls_secret_id" {
  description = "GCP Secret Manager secret ID storing the gateway TLS certificate and key"
  value       = google_secret_manager_secret.gateway_tls.secret_id
}

output "acme_account_secret_id" {
  description = "GCP Secret Manager secret ID storing the persisted ACME account (null when mode = 'selfsigned')"
  value       = var.mode == "lego" ? google_secret_manager_secret.acme_account[0].secret_id : null
}

output "k8s_namespace" {
  description = "Kubernetes namespace for the lego certificate sync CronJob"
  value       = var.k8s_namespace
}

output "k8s_service_account" {
  description = "Kubernetes ServiceAccount name for the lego certificate sync CronJob"
  value       = var.k8s_service_account
}
