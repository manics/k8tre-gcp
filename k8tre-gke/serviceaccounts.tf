# Direct Kubernetes ServiceAccount IAM bindings via GKE Workload Identity Federation

# External DNS Workload Identity
resource "google_project_iam_member" "external_dns" {
  count   = local.create_external_dns_pod_identity
  project = data.google_project.current.project_id
  role    = "roles/dns.admin"
  member  = "principal://iam.googleapis.com/projects/${data.google_project.current.number}/locations/global/workloadIdentityPools/${data.google_project.current.project_id}.svc.id.goog/subject/ns/externaldns/sa/externaldns-sa"

  depends_on = [google_container_cluster.primary]
}

# External Secrets Workload Identity
resource "google_project_iam_member" "external_secrets" {
  count   = local.create_pod_identities
  project = data.google_project.current.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = "principal://iam.googleapis.com/projects/${data.google_project.current.number}/locations/global/workloadIdentityPools/${data.google_project.current.project_id}.svc.id.goog/subject/ns/external-secrets/sa/external-secrets"

  depends_on = [google_container_cluster.primary]
}
