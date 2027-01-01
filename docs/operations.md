# Verify and operate FeatBit

[Deployment guide](../README.md) · [Support](../README.md#get-support)

## Verify the installation

1. Check that the AKS extension shows **Succeeded** and [the pods are ready](scaling.md#check-node-capacity-and-verify-changes).
2. On the intended network, sign in at the UI hostname over HTTPS. Change default credentials before adding public access.
3. Check that API and ELS each return HTTP 200 on both `/health/liveness` and `/health/readiness`. Verify an SDK receives a flag change and sends an event.

**Existing infrastructure.** Use your own hostnames, addresses and kubeconfig. If you have no public routes, verify the names are unreachable from the internet. For selective public access, test allowed and blocked hosts as in the [ELS example](existing-infrastructure.md#publish-only-the-evaluation-server). Skip the Terraform commands and teardown.

**Terraform environment.** Run commands in `terraform-src/` with [the dedicated kubeconfig arguments `$k`](terraform.md#verify-ingress-and-redis). Private DNS resolves inside the VNet. Even with [PostgreSQL peering](aks-existing-postgresql.md), check client access separately. For an end-to-end ingress test, use a client with private routing and DNS resolution to `10.82.0.240`. For HTTPS, the portal defaults to `featbit-ui-tls`, `featbit-api-tls` and `featbit-els-tls`. Use a trusted internal CA for the test names or adapt the DNS names and certificates to your domain.

## HTTPS and secure WebSockets

With private routing, open the UI hostname from `terraform output marketplace` over HTTPS. Traefik terminates TLS on port 443. The SDK event URL uses `https://<eval_host>` and the streaming base URL uses `wss://<eval_host>`. Both use the Evaluation Server certificate. Private clients use the internal ingress even for names that also have public records.

For an HTTPS test from a laptop without VPN, temporarily add the printed line to your hosts file, keep the tunnel open and visit the printed UI URL. This bypasses Azure Private DNS and the load balancer. Use the real hostnames for certificate checks.

```powershell
$m = terraform output -json marketplace | ConvertFrom-Json
"127.0.0.1 $($m.ui_host) $($m.api_host) $($m.eval_host)"
"https://$($m.ui_host)"
kubectl @k -n traefik port-forward --address 127.0.0.1 service/traefik 443:443
```

Stop the port-forward with Ctrl+C and remove the temporary hosts entries before testing public DNS.

## HTTP smoke test with the default names

Use this shortcut only with the default `.test` names. Keep HTTPS enabled on `.dev` domains. For a local HTTP test, turn off **Use HTTPS** in the installer, use disposable credentials and temporarily map the three names to loopback in your workstation's hosts file.

```text
127.0.0.1 ui.featbit.test api.featbit.test eval.featbit.test
```

```powershell
kubectl @k -n featbit get pods,ingress
kubectl @k -n traefik port-forward --address 127.0.0.1 service/traefik 80:80
```

Local port 80 must be available. Keep the tunnel open and visit `http://ui.featbit.test`. This path bypasses the internal load balancer and private DNS, so verify them separately when testing private access. Stop the port-forward and remove the hosts entries afterward. Never use plain HTTP for production.

## Test external access

Once all three private routes work, [publish selected services](public-ingress.md) if needed. [Check the public IP](public-ingress.md#check-public-access) for both allowed and rejected hosts. With `public_els`, an external SDK should connect but the UI and API should remain accessible only over the private network.

## Updates

Open **AKS → Settings → Extensions + applications → your FeatBit extension** to check the installed version and upgrade policy. The bundle version and FeatBit application version are separate.

- **New installations with the 1.0.5 wizard** start with **Cluster → Enable automatic minor and patch upgrades** unchecked. Schedule [extension updates](https://learn.microsoft.com/azure/aks/deploy-extensions-az-cli) yourself, including security fixes. Check the box if you want Azure to apply new minor and patch versions automatically. This controls the FeatBit extension independently of AKS upgrades.
- **Existing installations** keep their upgrade policy on an extension version update. The 1.0.4 wizard enabled automatic upgrades. Change that policy on the installed extension if you need a maintenance window. Reapplying the 1.0.5 ARM template is different. Pass your intended `autoUpgradeMinorVersion` and `redisAllowAdmin` values explicitly because both default to `false`.

Check the release's database requirements before upgrading. The extension does not migrate your external PostgreSQL schema. Back up the database, test any required migrations and verify UI login, API health and SDK updates afterward. Keep your infrastructure and the existing extension in place for a normal version update.

## Troubleshooting

| Symptom | First check |
| --- | --- |
| Cluster missing from the wizard | Select the resource group that owns the AKS cluster and check your access. |
| Extension or Helm times out | Check `kubectl -n featbit get pods` and namespace events. Inspect the affected pod's logs privately. Verify schema, application credentials, TLS and connectivity before retrying. |
| API or ELS is live but unready with an admin-mode `CLUSTER` error | Check [Redis Cluster readiness](postgresql-and-redis.md#redis-cluster-readiness) and the Redis service's command permissions. |
| UI opens but sign-in fails | Check that the **browser** resolves the API hostname, trusts its certificate and can reach it. A UI-only tunnel cannot reach a private API by itself. |
| SDK connects but misses updates | Check the ELS hostname, WebSocket upgrade handling, idle timeouts and reconnection. |
| A private service answers on the public IP | Inspect public ingress classes, wildcard routes and default backends. Remove unintended routes and retest against the IP. Removing DNS alone is insufficient. |

## Ask for help

[FeatBit support](https://www.featbit.co/support) covers community and enterprise support options. For deployment help, email [contact@featbit.co](mailto:contact@featbit.co). Share the bundle version, plan, storage tier, network layout, failing step and a redacted error. Keep passwords, tokens, private keys, kubeconfigs, Terraform state and unredacted logs out of tickets.
