# ReRun chart

Helm packaging of the always-on ReRun cloud deployment, plus its public entry point:

| Component | Objects |
|---|---|
| **ReRun** | A StatefulSet with two containers — the web viewer and the catalog server — its headless and web Services, and the catalog's data disk |
| **Entry point** | The APIG gateway and the path-routed Ingresses, including the catalog's gRPC route |

The public entry point is **optional and Volcengine-specific**: it renders APIG Ingresses and, if
asked, an `APIGInstance` CRD. On any other cluster set `apig.enabled=false` and everything else
still applies.

On-demand native viewer sessions are a separate chart: [`../rerun-native-session`](../rerun-native-session/).

## Install

Create the Secret first. The chart renders none of its own and refuses to install without
it — Helm keeps values verbatim in the release history, so a credential passed through values
stays readable to anyone who can run `helm get values`:

```bash
kubectl create namespace rerun

kubectl -n rerun create secret generic rerun-secrets \
    --from-literal=server_token_secret="$(openssl rand -base64 32)" \
    --from-literal=web_htpasswd="<user>:$(openssl passwd -apr1)"   # prompts for the password
```

That is the zero-credential default: no AK/SK anywhere — the viewer asks each user for their
own Volcengine credentials when an operation first needs them (kept for the session, updatable
from the menu). To bake in deployment-wide default credentials instead, add
`--from-literal=tos_access_key=<ak> --from-literal=tos_secret_key=<sk>` — the catalog's `tos://`
registration, automatic bucket CORS and the shared rrd-artifacts cache all sign with the
deployment pair, so leave it out only when those can wait.

Then install, naming that Secret rather than its contents:

```bash
helm install rerun deploy/helm/rerun -n rerun \
  --set image.rerun=<registry>/rerun:<tag> \
  --set secrets.existingSecret=rerun-secrets \
  --set apig.existingId=<gateway instance id>
```

In practice those flags live in a gitignored values file installed with `-f`. The image reference
has no default the chart could guess, so a missing one fails at render time rather than deploying
something broken. The full step-by-step, including how to find the gateway id, is in
[`docs/release/02-deploy.md`](../../../docs/release/02-deploy.md).

**Name the release `rerun`.** Object names derive from it, and it is what the documentation,
the deployment guide and the `rerun-native-session` chart's defaults assume. The one exception is
the ReRun workload itself, which is always `rerun-cloud` — its pod is `rerun-cloud-0` and its disk
`server-data-rerun-cloud-0` regardless of the release name.

The keys the application Secret must carry are `server_token_secret` whenever
`catalog.tokenAuth.enabled`, and `web_htpasswd` whenever `web.basicAuth.enabled`.
`tos_access_key`/`tos_secret_key`, `hf_token` and `tos_session_token` are all optional and read
with `optional: true`, so leaving any of them out simply leaves the matching feature off. The
Secret has to live in the release's namespace — Kubernetes does not let a pod reference a Secret
from another one.

`tos_session_token` is for STS temporary credentials, which only authenticate as an AK/SK/token
triple — without the token TOS rejects the pair as `InvalidAccessKeyId`. Every component signs
with it (the viewer, the catalog and native sessions), so a deployment can run
entirely on STS credentials; they expire on their own schedule — replace all three keys together,
then restart the pods.

## One region, not four endpoints

`tos.region` is the only address you set. Everything else follows Volcengine's own naming:

| Derived | Value | Used by |
|---|---|---|
| public endpoint | `https://tos-s3-<region>.volces.com` | the browser, and clients outside the cloud |
| internal endpoint | `https://tos-s3-<region>.ivolces.com` | the catalog server |
| presign endpoint | whichever `catalog.presignNetwork` names | the URLs handed to reading clients |

`tos.endpointPublic` / `tos.endpointInternal` override the derivation, and exist for the one case
that needs it: a cluster with no internal route to TOS, where the internal endpoint has to be set to
the public address.

`catalog.presignNetwork` is `public` (the default: training clients live outside the cloud) or
`internal` (every client is inside this VPC — faster, and no public traffic billed). A URL signed
for one network does not work on the other; the signature covers the host.

## Defaults worth knowing

| Value | Default | Notes |
|---|---|---|
| `image.rerun` | **required** | Full tagged reference; the chart tracks no image version |
| `secrets.existingSecret` | **required** | One Secret for every credential; the chart renders no Secret of its own |
| `tos.region` | `cn-beijing` | Both TOS endpoints are derived from it |
| `web.basePath` | empty | URL base path of the whole ReRun site, e.g. `/rerun` — see [Sharing the domain](#sharing-the-domain-webbasepath) |
| `web.basicAuth.enabled` | `true` | htpasswd account table, `web_htpasswd` in the Secret |
| `catalog.tokenAuth.enabled` | `true` | Signed catalog tokens; needs `server_token_secret` in the Secret |
| `catalog.presignNetwork` | `public` | Where the reading clients are |
| `catalog.storage` | `100Gi`, `ebs-essd` | Catalog database + file cache, kept on uninstall |
| `apig.enabled` | `true` | The deployment's only public entry point |
| `apig.create` | `false` | Adopt a gateway by default; `true` provisions one |

## Public entry point (APIG) — two ways

The gateway terminates HTTPS on an auto-assigned `*.volceapi.com` domain and routes by host and
path. Everything shares one host, which is what puts the viewer and the catalog on a single
domain:

```text
/                                         web viewer
/api  /catalog  /version                  catalog, plain HTTP
/rerun.cloud.v1alpha1.RerunCloudService   catalog, gRPC (a second Ingress: the backend-protocol
                                          annotation applies to a whole Ingress)
```

That is the default layout (`web.basePath` empty). With a base path, ReRun gives up the root, see
below.

Authentication deliberately does **not** happen at the gateway — a gateway-level JWT would make the
pages unopenable in a browser — so the backends do it, and the chart refuses to render a public
entry point with `web.basicAuth.enabled=false` or `catalog.tokenAuth.enabled=false`.

| Value | New gateway | Existing gateway | Notes |
|---|---|---|---|
| `apig.enabled` | `true` | `true` | Off means no public entry point |
| `apig.create` | `true` | `false` | Picks which mode |
| `apig.subnetIds` | **required** | — | Subnets in this cluster's VPC |
| `apig.existingId` | **must stay empty** | **required** | Gateway instance id, from the APIG console |
| `apig.ingressClassName` | optional | optional | Auto-resolved from the cluster by `existingId` at install time; set it only to render offline or to override |
| `apig.host` | recommended | recommended | Internal placeholder host, unique per gateway. Defaults to `<release>-web.apig.internal` |

Missing values fail at render time with a message naming the value, not later as an Ingress that
silently never gets an address.

### A. Provision a new gateway

```yaml
apig:
  enabled: true
  create: true
  subnetIds:
    - subnet-xxxxxxxxxxxxxxxxxxxxx       # availability zone A, in this cluster's VPC
    - subnet-yyyyyyyyyyyyyyyyyyyyy       # availability zone B
  host: rerun-web.apig.internal  # internal placeholder, unique per gateway
```

The gateway is replicated for HA, so two subnets in **different availability zones** let the
platform spread the replicas and their CLB across them. All of them must belong to *this* cluster's
VPC — a subnet copied from another cluster fails with "cannot be found from VPC" and stays Pending
forever. To find them, copy the `volcengine-loadbalancer-subnet-id` annotation off any healthy
LoadBalancer Service in the cluster.

One install is enough; there is nothing to feed back. Provisioning takes a few minutes:

```bash
kubectl get apiginstance rerun-apig -n rerun
```

Once it reports `Running`, its id appears in `status.id` and the Ingresses pick the gateway up by
ingress class.

⚠️ **Do not copy that id into `apig.existingId`.** `existingId` writes `spec.id`, which the CRD
treats as immutable, and the admission webhook then rejects every subsequent upgrade:

```text
spec.id: Forbidden: forbidden to update, old: , new: <id>
```

The release stays `failed` until the value is removed again. The chart refuses this combination up
front. `existingId` belongs to `create: false` only.

Gateway sizing (`instanceSpecCode`, `clbSpecCode`, `replicas`, `publicNetworkBillingType`,
`publicNetworkBandwidth`) is all optional — empty means the platform picks. If you do want to
control it, `1c2g` with `traffic` billing and a 200 Mbps cap is plenty: the gateway proxies UI and
API traffic, never dataset bytes, which clients read from TOS directly through presigned URLs.

⚠️ A gateway provisioned this way is **deleted by `helm uninstall`**, taking its `*.volceapi.com`
domain with it. Set `apig.retainOnDelete=true` *before* the uninstall to keep it — Helm reads that
from the manifest recorded in the release, so annotating the live object afterwards does not save
it.

### B. Adopt an existing gateway

```yaml
apig:
  enabled: true
  create: false
  existingId: gd9xxxxxxxxxxxxxxxxxx      # instance id from the APIG console
  host: rerun-web.apig.internal  # must not collide with a host already on it
```

The gateway's ingress class is looked up in the cluster by that id at install time (a wrong id
fails the install and lists the gateways). Offline rendering (`helm template` without a cluster)
cannot look anything up — pass `--dry-run=server`, or set `apig.ingressClassName` explicitly.

One step, and `helm uninstall` leaves the gateway alone. Use this for anything whose URL people have
bookmarked. The chart renders no `APIGInstance` in this mode — claiming a shared gateway into the
release would put it under `helm uninstall`.

⚠️ The gateway's name in the APIG console is frequently **not** the name Kubernetes shows. The
in-cluster object is `<instance-id>-apig-instance`, while the console lists whatever the gateway was
originally named. Match on the instance id, not the name.

## Sharing the domain (`web.basePath`)

When the domain belongs to something else — a platform that owns `/` and every other root
path — set `web.basePath`, e.g. `/rerun`. The whole ReRun site then lives under it and the web
Ingress carries one HTTP path:

```text
/rerun                                    Prefix -> rerun-cloud-web:80, forwarded unchanged (no rewrite)
                                          the viewer at /rerun/, plus /rerun/config.json, /rerun/downloads/,
                                          /rerun/docs/, /rerun/rrd-cache/, and the catalog's plain-HTTP
                                          endpoints /rerun/api/, /rerun/catalog/, /rerun/version, which
                                          the web container's nginx forwards to the catalog
/rerun.cloud.v1alpha1.RerunCloudService   catalog, gRPC — unchanged, at the origin root: rerun's catalog
                                          clients address a server by origin only (rerun+https://<domain>:443)
```

Nothing else: no `/`, `/api`, `/catalog` or `/version`. The web container gets `BASE_PATH`, and the
viewer derives everything else from where its page is served.

Users open `https://<domain>/rerun` (redirected to `/rerun/`); the SDK wheels move to
`https://<domain>/rerun/downloads/sdk/`, the catalog's `/catalog/sources` to
`https://<domain>/rerun/catalog/sources`. Catalog clients keep `rerun+https://<domain>:443`.

⚠️ The base path needs a ReRun image that renders its nginx site from `BASE_PATH` (this chart's
version or later). An older image keeps serving at `/`, which the `/rerun` route cannot reach.

## Upgrades and configuration changes

`helm upgrade rerun deploy/helm/rerun -n rerun -f …` is all it takes.

**Rotated credentials do not roll anything.** The chart cannot see inside a Secret it did not
create, so editing one changes nothing until the pods restart:

```bash
kubectl rollout restart statefulset/rerun-cloud -n rerun
```

## Things that will bite you

**The catalog PVC is immutable.** `catalog.storage.size` and `className` live in a
`volumeClaimTemplate`, which Kubernetes forbids changing after creation — an upgrade that touches
them is rejected. Resize by expanding the PVC directly (if the class supports online expansion) and
updating the value to match, or `kubectl delete sts --cascade=orphan` before reinstalling.

**The catalog PVC survives uninstall.** `server-data-rerun-cloud-0` is left behind with the catalog
database and cache, and a reinstall rebinds it. Delete it by hand to reclaim the disk.

**APIG hosts are routing keys, not DNS.** The real URL is an auto-assigned `*.volceapi.com` domain,
visible only at <https://console.volcengine.com/veapig> → instance → service list. `kubectl` cannot
read it. Never put an assigned `*.volceapi.com` name into `apig.host`, and never change `apig.host`
on a live deployment: the Ingress keeps its old ADDRESS, and a new host means a new public domain
that bookmarks have to follow (bucket CORS keeps working — the auto-installed rule uses the
region-wide gateway wildcard).

**Do not verify APIG by curling the CLB IP with a Host header.** It answers 401 with error code
010002 for every host, working ones included. Test the assigned domain instead.

**Selector labels are immutable.** Changing them means deleting and recreating the StatefulSet.

## Migrating from an earlier name

The chart and the release it installs are both called `rerun`. Up to 0.3.0 the chart was called
`dataverse` and bundled the curation console (and an optional vLLM for it); the console is a
product of its own now, deployed separately, and this chart is ReRun alone. Through 0.4.0 chart
and release were `dataverse-rerun`.

The selector labels carry the chart name and are immutable, so a release installed under either
earlier name cannot be upgraded in place — uninstall it and install again. Coming from
`dataverse-rerun`, only steps 3 and 4 apply; coming from `dataverse`, all of them do.

The release name moved too, so the objects derived from it are renamed: the web Ingress, the
catalog's gRPC Service and, with `apig.create=true`, the `APIGInstance` (`<old release>-web` →
`rerun-web`, and so on). The StatefulSet, its Services and both disks are named `rerun-cloud…`
whatever the release is called, so they are untouched.

1. Make sure the console runs from its own deployment. ⚠️ `helm uninstall` removes every object
   the old release rendered — by kind and name, without checking who uses it today. If the
   standalone console reuses the old names (StatefulSet and Service `<release>-curation`,
   ConfigMap `<release>-curation-site`), mark them first, and drop the mark afterwards:

   ```bash
   kubectl -n <namespace> annotate statefulset/<release>-curation service/<release>-curation \
       configmap/<release>-curation-site helm.sh/resource-policy=keep
   ```

2. Remove from the values file what this chart no longer reads: `image.curator`, `curator.*`,
   `vllm.*` and `web.daftUrl`. (Left in, they are ignored.) The Secret is yours and stays as it is
   — `curator_master_key` and `ark_api_key` are simply no longer read.
3. `helm uninstall <old release> -n <namespace>` — `dataverse` or `dataverse-rerun`. The
   catalog's disk `server-data-rerun-cloud-0` stays. A gateway the old release provisioned
   (`apig.create=true`) goes with it unless `apig.retainOnDelete=true` was already part of that
   release.
4. `helm install rerun … -f <values>`. The ReRun workload is named `rerun-cloud`
   whatever the release is called, so it binds the same disk again. To keep the public domain,
   set `apig.host` to the host the old release used (`dataverse-rerun-web.apig.internal`, or
   `dataverse-web.apig.internal` from the 0.3.0 chart) —
   the default now derives from the new release name, and a new host means a new domain.

The viewer no longer links to the console (no Diagnose buttons, no "Curate data" card) and no
longer opens datasets through console-signed URLs: a `tos://` link carrying `curator_dataset=…`
still opens, with the deployment's or the user's own credentials.

## Assumptions

- The cluster runs on Volcengine VKE with the `APIGInstance` CRD installed
  (`loadbalancer.vke.volcengine.com/v1beta1`). An install failing with "no matches for kind
  APIGInstance" does not have it — set `apig.enabled=false` and bring your own ingress.
- The Namespace is deliberately not part of the chart (`--create-namespace` handles it), so
  `helm uninstall` can never take the whole namespace with it.
