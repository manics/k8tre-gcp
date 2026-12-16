# Setup K8TRE and prerequisites


######################################################################
# OSS Cilium CNI (required for CiliumNetworkPolicy / CiliumClusterwideNetworkPolicy CRDs)
# https://docs.cilium.io/en/stable/installation/k8s-install-helm/

# Gateway API GRPCRoute CRD required by Cilium's Gateway API controller
# (GKE CHANNEL_STANDARD installs the other required Gateway API CRDs, but not grpcroutes)
data "http" "gateway_api_grpcroute_crd" {
  count = (var.deployment_stage >= 2) ? 1 : 0

  url = "https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/v1.5.1/config/crd/standard/gateway.networking.k8s.io_grpcroutes.yaml"
}

resource "kubernetes_manifest" "gateway_api_grpcroute_crd" {
  count = (var.deployment_stage >= 2) ? 1 : 0

  # Strip the empty 'status' block included in upstream CRD YAML (forbidden by kubernetes_manifest)
  manifest = {
    for k, v in yamldecode(data.http.gateway_api_grpcroute_crd[0].response_body) :
    k => v if k != "status"
  }

  field_manager {
    force_conflicts = true
  }

  depends_on = [module.k8tre-gke]

  provider = kubernetes.k8tre-dev
}

resource "helm_release" "cilium" {
  count = (var.deployment_stage >= 2) ? 1 : 0

  name       = "cilium"
  repository = "https://helm.cilium.io/"
  chart      = "cilium"
  version    = var.cilium_version
  namespace  = "kube-system"

  values = [
    yamlencode({
      nodeinit = {
        enabled            = true
        reconfigureKubelet = true
        removeCbrBridge    = true
      }
      cni = {
        binPath = "/home/kubernetes/bin"
      }
      gke = {
        enabled = true
      }
      ipam = {
        mode = "kubernetes"
      }
      ipv4NativeRoutingCIDR = local.gke_pods_cidr
      kubeProxyReplacement  = true
      bpf = {
        # Preserve GKE node iptables hooks (e.g. gke-metadata-server / Workload Identity)
        hostLegacyRouting = true
      }
      # Cilium manages internal-gateway (VPC-internal LB); GKE's native Gateway controller
      # manages external-gateway (gke-l7-global-external-managed)
      gatewayAPI = {
        enabled = true
      }
      rollOutCiliumPods = true
      operator = {
        rollOutPods = true
      }
      hubble = {
        relay = {
          enabled = true
        }
      }
    })
  ]

  depends_on = [module.k8tre-gke, kubernetes_manifest.gateway_api_grpcroute_crd]

  provider = helm.k8tre-dev
}


######################################################################
# Standard storage classes required by K8TRE
#
# - rwo-default: ReadWriteOnce backed by GCE Persistent Disk (var.rwo_disk_type, CMEK encrypted)
# - rwx-default: ReadWriteMany with two configurable options:
#     1. Default (enable_filestore_rwx = false): Cheap in-cluster NFS server + dynamic
#        provisioner backed by a GCE Persistent Disk (rwo-default), suitable for dev
#        and small production deployments (~$10/mo for 100 GiB).
#     2. Large-scale production (enable_filestore_rwx = true): GCP Filestore CSI dynamic
#        provisioning (supporting Filestore Multishares on Enterprise tier to share a
#        Filestore instance across up to 80 PVCs).

resource "kubernetes_storage_class_v1" "rwo-default" {
  count = (var.deployment_stage >= 2) ? 1 : 0

  metadata {
    name = "rwo-default"
    annotations = {
      "description" = "ReadWriteOnce - Single pod read-write access"
    }
  }
  storage_provisioner = "pd.csi.storage.gke.io"
  reclaim_policy      = "Delete"
  parameters = {
    type                    = var.rwo_disk_type
    disk-encryption-kms-key = google_kms_crypto_key.default-storage.id
  }
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true

  depends_on = [google_kms_crypto_key_iam_member.compute_service_agent]

  provider = kubernetes.k8tre-dev
}

# Option 1 (Default): Cheap in-cluster NFS dynamic provisioner backed by GCE Persistent Disk
resource "kubernetes_namespace_v1" "nfs_provisioner" {
  count = (var.deployment_stage >= 2 && !var.enable_filestore_rwx) ? 1 : 0

  metadata {
    name = "nfs-provisioner"
  }

  provider = kubernetes.k8tre-dev
}

resource "helm_release" "nfs_server_provisioner" {
  count = (var.deployment_stage >= 2 && !var.enable_filestore_rwx) ? 1 : 0

  name       = "nfs-server-provisioner"
  repository = "https://kubernetes-sigs.github.io/nfs-ganesha-server-and-external-provisioner/"
  chart      = "nfs-server-provisioner"
  version    = "1.8.0"
  namespace  = kubernetes_namespace_v1.nfs_provisioner[0].metadata[0].name

  values = [
    yamlencode({
      persistence = {
        enabled      = true
        storageClass = kubernetes_storage_class_v1.rwo-default[0].metadata[0].name
        size         = "${var.rwx_nfs_disk_size_gb}Gi"
      }
      storageClass = {
        create               = true
        name                 = "rwx-default"
        defaultClass         = false
        reclaimPolicy        = "Delete"
        allowVolumeExpansion = true
      }
    })
  ]

  depends_on = [helm_release.cilium, kubernetes_storage_class_v1.rwo-default, kubernetes_namespace_v1.nfs_provisioner]

  provider = helm.k8tre-dev
}

# Option 2 (Production): GCP Filestore CSI dynamic provisioning (disabled by default)
resource "kubernetes_storage_class_v1" "rwx-default-filestore" {
  count = (var.deployment_stage >= 2 && var.enable_filestore_rwx) ? 1 : 0

  metadata {
    name = "rwx-default"
    annotations = {
      "description" = "ReadWriteMany - Multi-pod shared read-write access (Filestore CSI)"
    }
  }
  storage_provisioner = "filestore.csi.storage.gke.io"
  reclaim_policy      = "Delete"
  parameters = merge(
    {
      tier    = var.rwx_filestore_tier
      network = google_compute_network.vpc.name
    },
    var.rwx_filestore_tier == "enterprise" ? {
      multishare      = "true"
      max-volume-size = "1024Gi"
    } : {},
    contains(["enterprise", "zonal", "regional"], var.rwx_filestore_tier) ? {
      instance-encryption-kms-key = google_kms_crypto_key.default-storage.id
    } : {},
  )
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true

  depends_on = [google_kms_crypto_key_iam_member.filestore_service_agent]

  provider = kubernetes.k8tre-dev
}


######################################################################
# ArgoCD

resource "kubernetes_namespace_v1" "argocd" {
  count = (var.deployment_stage >= 2) ? 1 : 0

  metadata {
    name = "argocd"
  }

  provider = kubernetes.k8tre-dev-argocd
}

# Create the plugin config map first so that it can be referenced later in the helm release.
resource "kubernetes_config_map_v1" "cmp_plugin" {
  count = (var.deployment_stage >= 2) ? 1 : 0

  metadata {
    name      = "cmp-plugin"
    namespace = kubernetes_namespace_v1.argocd[0].metadata[0].name
  }

  data = {
    "plugin.yaml" = <<-EOT
      apiVersion: argoproj.io/v1alpha1
      kind: ConfigManagementPlugin
      metadata:
        name: kustomize-with-envsubst
      spec:
        version: v1.0
        generate:
          command: [sh, -c]
          args:
            - >-
              kustomize build --enable-helm --load-restrictor LoadRestrictionsNone . |
                sed "
                  s/\$${ENVIRONMENT}/$${ARGOCD_ENV_ENVIRONMENT}/g;
                  s/\$${DOMAIN}/$${ARGOCD_ENV_DOMAIN}/g;
                  s/\\.ENVIRONMENT\\./.$${ARGOCD_ENV_ENVIRONMENT}./g;
                  s/\\.DOMAIN/.$${ARGOCD_ENV_DOMAIN}/g;
                  s/^ENVIRONMENT$/$${ARGOCD_ENV_ENVIRONMENT}/g;
                  s/^DOMAIN$/$${ARGOCD_ENV_DOMAIN}/g;

                  s/\$${CLUSTER_NAME}/$${ARGOCD_ENV_CLUSTER_NAME}/g;
                  s/\$${REGION}/$${ARGOCD_ENV_REGION}/g;
                  s/\$${PROJECT_ID}/$${ARGOCD_ENV_PROJECT_ID}/g;
                  s/\$${GATEWAY_IP_NAME}/$${ARGOCD_ENV_GATEWAY_IP_NAME}/g;
                  s|\$${GATEWAY_ALLOWED_CIDRS}|$${ARGOCD_ENV_GATEWAY_ALLOWED_CIDRS}|g;
                "
    EOT
  }

  provider = kubernetes.k8tre-dev-argocd
}

# https://github.com/argoproj/argo-helm/tree/argo-cd-9.0.5/charts/argo-cd
resource "helm_release" "argocd" {
  count = (var.deployment_stage >= 2) ? 1 : 0

  name       = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = var.argocd_version
  namespace  = kubernetes_namespace_v1.argocd[0].metadata[0].name

  set = [
    {
      name  = "global.logging.level"
      value = "debug"
    },
    {
      name  = "configs.params.server.insecure"
      value = "true"
    },
    # https://github.com/argoproj/argo-helm/issues/1817
    {
      name  = "configs.cm.kustomize\\.buildOptions"
      value = "--enable-helm --load-restrictor LoadRestrictionsNone"
    },
  ]

  # Specify the custom plugin extra containers, volumes, and GKE Workload Identity annotations.
  values = [
    yamlencode({
      controller = {
        serviceAccount = {
          annotations = {
            "iam.gke.io/gcp-service-account" = module.k8tre-argocd-gke.argocd_service_account_email
          }
        }
      }
      server = {
        serviceAccount = {
          annotations = {
            "iam.gke.io/gcp-service-account" = module.k8tre-argocd-gke.argocd_service_account_email
          }
        }
      }
      applicationSet = {
        serviceAccount = {
          annotations = {
            "iam.gke.io/gcp-service-account" = module.k8tre-argocd-gke.argocd_service_account_email
          }
        }
      }
      repoServer = {
        # Default timeoutSeconds (1s) can trip during initial multi-app kustomize/helm fan-out
        livenessProbe = {
          timeoutSeconds   = 5
          failureThreshold = 6
        }
        volumes = [
          {
            name = "cmp-plugin"
            configMap = {
              name = "cmp-plugin"
            }
          }
        ]
        extraContainers = [
          {
            name    = "cmp-kustomize-envsubst"
            command = ["/var/run/argocd/argocd-cmp-server"]
            image   = "quay.io/argoproj/argocd:{{ .Chart.AppVersion }}"
            securityContext = {
              runAsNonRoot             = true
              runAsUser                = 999
              allowPrivilegeEscalation = false
              readOnlyRootFilesystem   = true
              capabilities = {
                drop = ["ALL"]
              }
              seccompProfile = {
                type = "RuntimeDefault"
              }
            }
            volumeMounts = [
              {
                mountPath = "/var/run/argocd"
                name      = "var-files"
              },
              {
                mountPath = "/home/argocd/cmp-server/plugins"
                name      = "plugins"
              },
              {
                mountPath = "/tmp"
                name      = "tmp"
              },
              {
                mountPath = "/home/argocd/cmp-server/config/plugin.yaml"
                subPath   = "plugin.yaml"
                name      = "cmp-plugin"
              }
            ]
          }
        ]
      }
    })
  ]

  depends_on = [kubernetes_namespace_v1.argocd, kubernetes_config_map_v1.cmp_plugin]

  provider = helm.k8tre-dev-argocd
}


# Add k8tre-dev cluster to ArgoCD (using GKE Workload Identity & internal private endpoint)
resource "kubernetes_secret_v1" "argocd-cluster-k8tre-dev" {
  count = (var.deployment_stage >= 2) ? 1 : 0

  metadata {
    name      = "argocd-cluster-${module.k8tre-gke.cluster_name}"
    namespace = kubernetes_namespace_v1.argocd[0].metadata[0].name
    labels = merge(
      { "argocd.argoproj.io/secret-type" = "cluster" },
      var.k8tre_cluster_labels,
      {
        "cluster-name" : module.k8tre-gke.cluster_name,
        "external-domain" : var.dns_domain,
        "region" : var.region,
        "project-id" : var.google_project,
        "gateway-ip-name" : google_compute_address.gateway.name,
      },
      var.k8tre_cluster_label_overrides,
    )
    annotations = {
      "gateway-allowed-cidrs" = "[${join(",", local.allow_ips)}]"
    }
  }
  data = {
    config = jsonencode({
      execProviderConfig = {
        command    = "argocd-k8s-auth"
        args       = ["gcp"]
        apiVersion = "client.authentication.k8s.io/v1beta1"
      }
      tlsClientConfig = {
        caData = module.k8tre-gke.cluster_ca_certificate
      }
    })
    name   = module.k8tre-gke.cluster_name
    server = "https://${module.k8tre-gke.cluster_private_endpoint}"
  }

  provider = kubernetes.k8tre-dev-argocd
}

# https://github.com/k8tre/k8tre/blob/main/app_of_apps/root-app-of-apps.yaml
data "http" "k8tre-root-app" {
  count = (var.deployment_stage >= 3) && var.install_k8tre ? 1 : 0

  url = "https://github.com/${var.k8tre_github_repo}/raw/refs/heads/${var.k8tre_github_ref}/app_of_apps/root-app-of-apps.yaml"
}

resource "kubernetes_manifest" "argocd-root-app-of-apps" {
  count = (var.deployment_stage >= 3) && var.install_k8tre ? 1 : 0

  manifest = yamldecode(
    replace(
      replace(
        data.http.k8tre-root-app[0].response_body,
        "main", var.k8tre_github_ref
      ),
      "k8tre/k8tre", var.k8tre_github_repo
    )
  )

  # This is a CRD, so ArgoCD and Cilium must be deployed first
  depends_on = [helm_release.argocd, helm_release.cilium]

  provider = kubernetes.k8tre-dev-argocd
}

locals {
  additional_k8s_manifests = (var.deployment_stage >= 3) ? toset(var.additional_k8s_manifests) : toset([])
}

resource "kubernetes_manifest" "additional-argocd-app" {
  for_each = local.additional_k8s_manifests

  manifest = yamldecode(file(each.value))

  depends_on = [helm_release.argocd]

  provider = kubernetes.k8tre-dev-argocd
}


######################################################################
# Gateway TLS Certificate Sync CronJob on k8tre-dev-argocd
# Runs lego (Google Trust Services DNS-PERSIST-01) and uploads {"tls.crt","tls.key"}
# to GCP Secret Manager ("gateway-tls") using direct KSA Workload Identity Federation.

resource "kubernetes_namespace_v1" "cert_sync" {
  count = (var.deployment_stage >= 2 && var.gateway_tls_mode == "lego") ? 1 : 0

  metadata {
    name = module.certificate.k8s_namespace
  }

  provider = kubernetes.k8tre-dev-argocd
}

resource "kubernetes_service_account_v1" "lego_cert_sync" {
  count = (var.deployment_stage >= 2 && var.gateway_tls_mode == "lego") ? 1 : 0

  metadata {
    name      = module.certificate.k8s_service_account
    namespace = kubernetes_namespace_v1.cert_sync[0].metadata[0].name
  }

  provider = kubernetes.k8tre-dev-argocd
}

resource "kubernetes_cron_job_v1" "lego_cert_sync" {
  count = (var.deployment_stage >= 2 && var.gateway_tls_mode == "lego") ? 1 : 0

  metadata {
    name      = "lego-cert-sync"
    namespace = kubernetes_namespace_v1.cert_sync[0].metadata[0].name
  }

  spec {
    schedule                      = "0 3 * * 1"
    concurrency_policy            = "Forbid"
    successful_jobs_history_limit = 3
    failed_jobs_history_limit     = 3

    job_template {
      metadata {
        labels = {
          app = "lego-cert-sync"
        }
      }

      spec {
        backoff_limit           = 1
        active_deadline_seconds = 300

        template {
          metadata {
            labels = {
              app = "lego-cert-sync"
            }
          }

          spec {
            service_account_name = kubernetes_service_account_v1.lego_cert_sync[0].metadata[0].name
            restart_policy       = "Never"

            container {
              name  = "lego-cert-sync"
              image = var.lego_cert_sync_image

              env {
                name  = "GCP_PROJECT"
                value = var.google_project
              }
              env {
                name  = "DOMAIN"
                value = var.dns_domain
              }
              env {
                name  = "ACME_EMAIL"
                value = var.lego_acme_email
              }
              env {
                name  = "ACME_SERVER"
                value = var.lego_acme_server
              }
              env {
                name  = "TLS_SECRET_ID"
                value = module.certificate.tls_secret_id
              }
              env {
                name  = "ACCOUNT_SECRET_ID"
                value = module.certificate.acme_account_secret_id
              }
              env {
                name  = "RENEW_DAYS"
                value = "30"
              }

              resources {
                requests = {
                  cpu    = "100m"
                  memory = "128Mi"
                }
                limits = {
                  cpu    = "500m"
                  memory = "512Mi"
                }
              }

              security_context {
                run_as_non_root            = true
                allow_privilege_escalation = false
                capabilities {
                  drop = ["ALL"]
                }
              }
            }
          }
        }
      }
    }
  }

  depends_on = [module.certificate]

  provider = kubernetes.k8tre-dev-argocd
}
