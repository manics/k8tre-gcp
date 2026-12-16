output "kubeconfig_command_k8tre-dev" {
  description = "Create kubeconfig for k8tre-dev"
  value       = "gcloud container clusters get-credentials ${module.k8tre-gke.cluster_name} --location ${module.k8tre-gke.cluster_location}"
}

output "kubeconfig_command_k8tre-argocd-dev" {
  description = "Create kubeconfig for k8tre-argocd-dev"
  value       = "gcloud container clusters get-credentials ${module.k8tre-argocd-gke.cluster_name} --location ${module.k8tre-argocd-gke.cluster_location}"
}

output "name" {
  description = "Name used for most resources"
  value       = var.name
}

output "vpc_name" {
  description = "VPC Network Name"
  value       = google_compute_network.vpc.name
}

output "k8tre_cluster_name" {
  description = "K8TRE dev cluster name"
  value       = module.k8tre-gke.cluster_name
}

output "k8tre_argocd_cluster_name" {
  description = "K8TRE dev ArgoCD cluster name"
  value       = module.k8tre-argocd-gke.cluster_name
}

output "k8tre_gke_access_service_account" {
  description = "K8TRE GKE deployment service account email"
  value       = module.k8tre-gke.gke_access_service_account
}

output "gcs_fuse_service_account_email" {
  description = "GCS Fuse Workload Identity Google Service Account email"
  value       = module.k8tre-gke.gcs_fuse_service_account_email
}

output "gateway_ip_name" {
  description = "GCP regional static IP resource name (STANDARD tier) for K8TRE Cilium Gateway"
  value       = google_compute_address.gateway.name
}

output "gateway_ip_address" {
  description = "GCP regional static IP address (STANDARD tier) for K8TRE Cilium Gateway"
  value       = google_compute_address.gateway.address
}

output "gateway_tls_secret_id" {
  description = "GCP Secret Manager secret ID storing the gateway TLS certificate and key"
  value       = module.certificate.tls_secret_id
}

output "lego_cert_sync_command" {
  description = "Command to manually trigger the lego DNS-PERSIST-01 CronJob on k8tre-dev-argocd (null when gateway_tls_mode = 'selfsigned')"
  value       = var.gateway_tls_mode == "lego" ? "kubectl create job -n ${module.certificate.k8s_namespace} --from=cronjob/lego-cert-sync lego-cert-sync-manual" : null
}

output "proxy_instance_name" {
  description = "Transparent proxy Compute Engine VM instance name if enabled"
  value       = module.transparent-proxy[*].proxy_instance_name
}

output "gcs_studydata_bucket_name" {
  description = "Name of the GCS studydata bucket"
  value       = google_storage_bucket.studydata.name
}
