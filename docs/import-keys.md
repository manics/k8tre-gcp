# Recovering storage encryption keys after `terraform destroy`

If you run `terraform destroy` and attempt to redeploy with `terraform apply ...` it will fail because the storage encryption keys are pending deletion, but the resource still exists.

To get around this add this to a TF file:

```tf
import {
  to = google_kms_key_ring.default-storage
  id = "projects/daretetredev/locations/europe-west2/keyRings/k8tre-dev-keyring"
}

import {
  to = google_kms_crypto_key.default-storage
  id = "projects/daretetredev/locations/europe-west2/keyRings/k8tre-dev-keyring/cryptoKeys/k8tre-dev-default-storage"
}
```

Run a targetted apply:

```sh
terraform apply -var-file=overrides.tfvars -var deployment_stage=0 \
  -target=google_kms_key_ring.default-storage -target=google_kms_crypto_key.default-storage
```

Go to the Google Cloud console, find the KMS key, either restore/enable it, or create a new version.
