######################################################################
# Enable required GCP Project APIs

locals {
  required_gcp_apis = toset(concat([
    "certificatemanager.googleapis.com",
    "cloudkms.googleapis.com",
    "compute.googleapis.com",
    "container.googleapis.com",
    "dns.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "secretmanager.googleapis.com",
    "storage.googleapis.com",
    "sts.googleapis.com",
  ], var.enable_filestore_rwx ? ["file.googleapis.com"] : []))
}

resource "google_project_service" "required_apis" {
  for_each           = local.required_gcp_apis
  service            = each.value
  disable_on_destroy = false
}

data "google_project" "current" {
  depends_on = [google_project_service.required_apis]
}

data "google_storage_project_service_account" "gcs_account" {
  depends_on = [google_project_service.required_apis]
}


######################################################################
# Storage encryption key (GCP Cloud KMS) & Service Agent Permissions

resource "google_kms_key_ring" "default-storage" {
  name       = "${var.name}-keyring"
  location   = var.region
  depends_on = [google_project_service.required_apis]
}

resource "google_kms_crypto_key" "default-storage" {
  name            = "${var.name}-default-storage"
  key_ring        = google_kms_key_ring.default-storage.id
  rotation_period = "2592000s" # 30 days
}

resource "google_kms_crypto_key_iam_member" "gcs_service_agent" {
  crypto_key_id = google_kms_crypto_key.default-storage.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${data.google_storage_project_service_account.gcs_account.email_address}"
}

resource "google_kms_crypto_key_iam_member" "compute_service_agent" {
  crypto_key_id = google_kms_crypto_key.default-storage.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:service-${data.google_project.current.number}@compute-system.iam.gserviceaccount.com"
}

resource "google_kms_crypto_key_iam_member" "gke_service_agent" {
  crypto_key_id = google_kms_crypto_key.default-storage.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:service-${data.google_project.current.number}@container-engine-robot.iam.gserviceaccount.com"
}

resource "google_kms_crypto_key_iam_member" "filestore_service_agent" {
  count         = var.enable_filestore_rwx ? 1 : 0
  crypto_key_id = google_kms_crypto_key.default-storage.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:service-${data.google_project.current.number}@cloud-filer.iam.gserviceaccount.com"
}


######################################################################
# Bucket for study data (GCS)

resource "google_storage_bucket" "studydata" {
  name                        = "${var.name}-studydata-${data.google_project.current.name}"
  location                    = var.region
  force_destroy               = false
  public_access_prevention    = "enforced"
  uniform_bucket_level_access = true

  encryption {
    default_kms_key_name = google_kms_crypto_key.default-storage.id
  }

  depends_on = [google_kms_crypto_key_iam_member.gcs_service_agent]
}


######################################################################
# Bucket for storing configuration

resource "google_storage_bucket" "services_config" {
  name                        = "${var.name}-config-${data.google_project.current.name}"
  location                    = var.region
  force_destroy               = true
  public_access_prevention    = "enforced"
  uniform_bucket_level_access = true
}


######################################################################
# Private Google Access Route & DNS (GCP Equivalent of AWS VPC Endpoints)
# Ensures Google APIs (*.googleapis.com) route via Private Google Access
# rather than through the Squid transparent proxy when 0.0.0.0/0 is proxied.

# https://docs.cloud.google.com/vpc/docs/configure-private-google-access

# TODO: Look at restricted VPC service controls https://docs.cloud.google.com/vpc-service-controls/docs/overview

locals {
  pga_vip_ips = [
    "199.36.153.8",
    "199.36.153.9",
    "199.36.153.10",
    "199.36.153.11"
  ]

  pga_zones = {
    "googleapis" = {
      dns_name     = "googleapis.com.",
      cname_target = "private.googleapis.com."
    }
    "gcr" = {
      dns_name     = "gcr.io.",
      cname_target = "gcr.io."
    }
    # "pkg-dev" = {
    #   dns_name     = "pkg.dev.",
    #   cname_target = "pkg.dev."
    # }
  }

  pga_dest_ranges = [
    "199.36.153.8/30", # private.googleapis.com VIP
    "34.126.0.0/18"    # Artifact Registry / Cloud Storage data backend VIPs
  ]
}

resource "google_compute_route" "private_google_access" {
  for_each         = toset(local.pga_dest_ranges)
  name             = "${var.name}-pga-${replace(replace(each.value, ".", "-"), "/", "-")}"
  dest_range       = each.value
  network          = google_compute_network.vpc.name
  next_hop_gateway = "default-internet-gateway"
  priority         = 800
}

resource "google_dns_managed_zone" "pga_zones" {
  for_each    = local.pga_zones
  name        = "${var.name}-private-${each.key}"
  dns_name    = each.value.dns_name
  description = "Private Google Access DNS zone for ${each.value.dns_name}"
  visibility  = "private"

  private_visibility_config {
    networks {
      network_url = google_compute_network.vpc.id
    }
  }
}

resource "google_dns_record_set" "pga_a_records" {
  for_each     = local.pga_zones
  managed_zone = google_dns_managed_zone.pga_zones[each.key].name
  name         = each.value.cname_target
  type         = "A"
  ttl          = 300
  rrdatas      = local.pga_vip_ips
}

resource "google_dns_record_set" "pga_cnames" {
  for_each     = local.pga_zones
  managed_zone = google_dns_managed_zone.pga_zones[each.key].name
  name         = "*.${each.value.dns_name}"
  type         = "CNAME"
  ttl          = 300
  rrdatas      = [each.value.cname_target]
}

######################################################################
# DNS (Cloud DNS)

module "dnsresolver" {
  source = "./dnsresolver"
  name   = var.dns_domain

  vpc = google_compute_network.vpc.id

  static-ttl = 3600
  static     = []

  private-records = {
    "_ldap._tcp.gc._msdcs.ad SRV" = ["0 100 3268 dc0.ad.${var.dns_domain}."]
    "_kerberos._tcp.ad SRV"       = ["0 100 88 dc0.ad.${var.dns_domain}."]
    "_kerberos._udp.ad SRV"       = ["0 100 88 dc0.ad.${var.dns_domain}."]
    "_ldap._tcp.ad SRV"           = ["0 100 389 dc0.ad.${var.dns_domain}."]
    "_ldap._udp.ad SRV"           = ["0 100 389 dc0.ad.${var.dns_domain}."]
  }

  create_public_zone = var.create_public_zone

  depends_on = [google_project_service.required_apis]
}


######################################################################
# Certificate

module "certificate" {
  count = var.request_certificate == "none" ? 0 : 1

  source = "./certificate"

  domain_name               = "*.${var.dns_domain}"
  subject_alternative_names = [var.dns_domain]

  request_gcp_certificate = var.request_certificate == "gcp" ? true : false

  depends_on = [google_project_service.required_apis]
}

# GKE Global External Application Load Balancer (gke-l7-global-external-managed)
# creates Global Forwarding Rules using the project default network tier, which must be PREMIUM.
resource "google_compute_project_default_network_tier" "default" {
  network_tier = "PREMIUM"

  depends_on = [google_project_service.required_apis]
}

# Static global external IP (PREMIUM tier) for K8TRE GKE Gateway.
# Protected with prevent_destroy so `tofu destroy` cannot accidentally release the IP.
#
# To destroy and redeploy everything else while keeping this IP:
#   1. Remove the IP from state before destroying:
#        tofu state rm google_compute_global_address.gateway
#   2. Destroy the rest of the infrastructure:
#        tofu destroy
#   3. Re-import the existing IP before re-applying (either uncomment the `import`
#      block below or run `tofu import`):
#        tofu import google_compute_global_address.gateway projects/<PROJECT_ID>/global/addresses/<NAME>-gateway-ip
#
# import {
#   to = google_compute_global_address.gateway
#   id = "projects/${var.google_project}/global/addresses/${var.name}-gateway-ip"
# }
resource "google_compute_global_address" "gateway" {
  name         = "${var.name}-gateway-ip"
  address_type = "EXTERNAL"
  ip_version   = "IPV4"
  description  = "Static global external IP (PREMIUM tier) for K8TRE GKE Gateway"

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.required_apis]
}

resource "google_compute_security_policy" "gateway_allowlist" {
  name        = "${var.name}-gateway-allowlist"
  description = "Cloud Armor IP allowlist for K8TRE GKE Gateway"
  type        = "CLOUD_ARMOR"

  dynamic "rule" {
    for_each = chunklist(
      distinct(concat(local.allow_ips, [for a in google_compute_address.nat : "${a.address}/32"])),
      10
    )
    content {
      action      = "allow"
      priority    = 1000 + rule.key
      description = "Allow configured CIDRs (batch ${rule.key + 1})"
      match {
        versioned_expr = "SRC_IPS_V1"
        config {
          src_ip_ranges = rule.value
        }
      }
    }
  }

  rule {
    action      = "deny(403)"
    priority    = 2147483647
    description = "Default deny all"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
  }

  depends_on = [google_project_service.required_apis]
}


######################################################################
# Transparent proxy

module "transparent-proxy" {
  count = var.require_outbound_proxy ? 1 : 0

  source                = "./transparent-proxy"
  name                  = var.name
  region                = var.region
  zone                  = var.zone
  network               = google_compute_network.vpc.name
  public_subnet         = google_compute_subnetwork.public_subnet.name
  allowed_source_ranges = local.internal_cluster_cidrs
  outbound_proxy_cidrs  = var.outbound_proxy_cidrs

  gcs_config_bucket = google_storage_bucket.services_config.name
  allowed_domains   = concat(var.default_outbound_proxy_allowed_domains, var.additional_outbound_proxy_allowed_domains)
}
