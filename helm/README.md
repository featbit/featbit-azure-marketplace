# ACR images for direct Helm installs

[Deployment guide](../README.md) · [Support](../README.md#get-support)

Skip this section for Marketplace installations. For an independent [FeatBit Helm release](https://github.com/featbit/featbit-charts), the [ACR example](values-acr.example.yaml) overrides only the UI, API and Evaluation Server images. Other services and init containers keep their existing settings.

From the repository root, copy the example to `helm/values-acr.local.yaml`. Set the login server and tag for a registry containing all three repositories. Check [AKS pull access](https://learn.microsoft.com/azure/aks/cluster-container-registry-integration) or supply an existing pull secret name. Pass `-f helm/values-acr.local.yaml` after your usual values files. A direct Helm install does not create a Marketplace extension.
