{{/*
Resource-name prefix. The release name as-is when it already contains the chart name (a release
simply called `dataverse-rerun`), otherwise <release>-dataverse-rerun — so two installs in one
namespace never collide.
*/}}
{{- define "dataverse-rerun.fullname" -}}
{{- if contains .Chart.Name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/*
ReRun workload resource name. Fixed, not derived from the release: the web-viewer + catalog
StatefulSet, its pod (`rerun-cloud-0`), Services and PVC (`server-data-rerun-cloud-0`) all carry
this name — which is what lets a reinstall under another release name pick the same data disk up
again — while the gateway objects are named after the release.
*/}}
{{- define "dataverse-rerun.rerunName" -}}
rerun-cloud
{{- end -}}

{{/*
Pod annotations that move a workload onto VCI, or nothing at all when vci.enabled is false.

Two annotations, and both are required. `burst-to-vci` is what the platform's admission webhook
looks for — note it is an ANNOTATION: written as a label it is accepted, ignored, and the pod
quietly lands on an ordinary node. `preferred-instance-family` is set explicitly: a
family without a size matching the pod's limits leaves it Pending with
InvalidParameter.InstanceTypeMismatch.

No nodeSelector or toleration here on purpose. The webhook adds both, and adding our own
nodeSelector would override the one it injects — which then also means supplying the virtual
nodes' taint toleration by hand. Leaving scheduling to the webhook is also what lets the catalog's
existing EBS volume pick its own availability zone: the virtual nodes carry topology labels, so the
scheduler matches the volume to the virtual node in its zone without being told.
*/}}
{{- define "dataverse-rerun.vciAnnotations" -}}
{{- if .Values.vci.enabled -}}
vke.volcengine.com/burst-to-vci: enforce
vci.vke.volcengine.com/preferred-instance-family: {{ required "vci.instanceFamily is required when vci.enabled — see values.yaml" .Values.vci.instanceFamily | quote }}
{{- end -}}
{{- end -}}

{{/* Labels shared by every object */}}
{{- define "dataverse-rerun.labels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/*
Selector labels. A StatefulSet's selector is IMMUTABLE, so this set can never change once it ships
— keep it minimal and free of the version. The caller passes the component name ("rerun").
*/}}
{{- define "dataverse-rerun.selectorLabels" -}}
app.kubernetes.io/name: {{ .root.Chart.Name }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/* ── Images ──────────────────────────────────────────────────────────────────────────────── */}}

{{/*
The ReRun image reference, as one full string. The chart ships no default, and the reference must
carry an explicit tag (or digest) — an untagged one silently means `latest`, which no build ever
pushes, and would surface much later as a confusing ImagePullBackOff.
*/}}
{{- define "dataverse-rerun.image" -}}
{{- if not .Values.image.rerun }}
{{- fail "image.rerun is required: the full rerun image reference, e.g. <registry>/rerun:<tag>. The chart does not track the image version." }}
{{- end }}
{{- if not (splitList "/" .Values.image.rerun | last | contains ":") }}
{{- fail (printf "image.rerun must include an explicit tag (got %q): an untagged reference means `latest`, which is never published." .Values.image.rerun) }}
{{- end }}
{{- .Values.image.rerun }}
{{- end -}}

{{/* ── TOS endpoints ───────────────────────────────────────────────────────────────────────── */}}

{{/*
Volcengine names its TOS endpoints after the region, so one region is enough to derive both. An
explicit value in tos.* always wins, for the cases the pattern does not cover (an S3-compatible
endpoint, or a cluster with no internal route to TOS).
*/}}
{{- define "dataverse-rerun.tos.endpointPublic" -}}
{{- if .Values.tos.endpointPublic }}
{{- .Values.tos.endpointPublic }}
{{- else }}
{{- printf "https://tos-s3-%s.volces.com" (include "dataverse-rerun.tos.region" .) }}
{{- end }}
{{- end -}}

{{- define "dataverse-rerun.tos.endpointInternal" -}}
{{- if .Values.tos.endpointInternal }}
{{- .Values.tos.endpointInternal }}
{{- else }}
{{- printf "https://tos-s3-%s.ivolces.com" (include "dataverse-rerun.tos.region" .) }}
{{- end }}
{{- end -}}

{{- define "dataverse-rerun.tos.region" -}}
{{- if not .Values.tos.region }}
{{- fail "tos.region is required: the TOS endpoints are derived from it (https://tos-s3-<region>.volces.com and its internal .ivolces.com counterpart). Override tos.endpointPublic / tos.endpointInternal only when that pattern does not fit." }}
{{- end }}
{{- .Values.tos.region }}
{{- end -}}

{{/*
The endpoint presigned URLs are signed for. `public` and `internal` pick one of the two endpoints
above — the signature covers the host, so a URL signed for one network does not work on the other.
*/}}
{{- define "dataverse-rerun.presignEndpoint" -}}
{{- if eq .Values.catalog.presignNetwork "public" }}
{{- include "dataverse-rerun.tos.endpointPublic" . }}
{{- else if eq .Values.catalog.presignNetwork "internal" }}
{{- include "dataverse-rerun.tos.endpointInternal" . }}
{{- else }}
{{- fail (printf "catalog.presignNetwork must be \"public\" or \"internal\", got %q." .Values.catalog.presignNetwork) }}
{{- end }}
{{- end -}}

{{/* ── Web viewer URL layout ──────────────────────────────────────────────────────────────── */}}

{{/*
web.basePath normalized: no trailing slash, empty = the origin root (`/` alone means the root too).
Checked with the same rule as the container's own renderer (deploy/render-nginx-conf.sh) — plain
path segments only — so a bad value fails here instead of crash-looping the web container.
*/}}
{{- define "dataverse-rerun.web.basePath" -}}
{{- $path := regexReplaceAll "/+$" (trim (.Values.web.basePath | default "")) "" -}}
{{- if and $path (or (not (regexMatch "^(/[A-Za-z0-9._~-]+)+$" $path)) (regexMatch "(^|/)\\.\\.?(/|$)" $path)) -}}
{{- fail (printf "web.basePath must be empty or a plain URL path such as /rerun (segments of letters, digits and ._~- only), got %q." .Values.web.basePath) -}}
{{- end -}}
{{- $path -}}
{{- end -}}

{{/* ── Secrets ─────────────────────────────────────────────────────────────────────────────── */}}

{{/*
The application-credentials Secret. Always one you created beforehand — the chart renders no Secret
of its own, because Helm keeps values verbatim in the release history where `helm get values` can
read them back.
*/}}
{{- define "dataverse-rerun.viewerSecretName" -}}
{{- if not .Values.secrets.existingSecret }}
{{- fail "secrets.existingSecret is required: the name of a Secret in this namespace carrying the deployment credentials — tos_access_key/tos_secret_key (optional: without them the viewer prompts each user per session), server_token_secret (when catalog.tokenAuth.enabled) and web_htpasswd (when web.basicAuth.enabled).\n  kubectl -n <namespace> create secret generic dataverse-rerun-secrets --from-literal=server_token_secret=\"$(openssl rand -base64 32)\" --from-literal=web_htpasswd='<user>:<hash>'   (add --from-literal=tos_access_key/tos_secret_key only for deployment-wide default credentials)\nThe chart deliberately cannot build it from values: Helm stores values verbatim in the release history, where anyone who can run `helm get values` could read the credentials back." }}
{{- end }}
{{- .Values.secrets.existingSecret -}}
{{- end -}}

{{/* ── APIG ────────────────────────────────────────────────────────────────────────────────── */}}

{{/*
The adopted gateway's instance id: apig.existingId when set, else discovered from the cluster —
when exactly one APIGInstance exists, that one is the gateway (the common case: a cluster has one
gateway). Ambiguity and offline renders fail with the way out, never guess.
*/}}
{{- define "dataverse-rerun.apig.resolvedId" -}}
{{- if .Values.apig.existingId }}
{{- .Values.apig.existingId }}
{{- else }}
{{- $ids := list }}
{{- range (lookup "loadbalancer.vke.volcengine.com/v1beta1" "APIGInstance" "" "").items }}
{{- with (dig "status" "id" "" .) | default (dig "spec" "id" "" .) }}
{{- $ids = append $ids . }}
{{- end }}
{{- end }}
{{- $ids = $ids | uniq }}
{{- if eq (len $ids) 1 }}
{{- first $ids }}
{{- else if gt (len $ids) 1 }}
{{- fail (printf "apig.existingId is required: this cluster has %d APIG gateways and the chart will not guess. Pick one:\n  kubectl get apiginstance -A -o custom-columns=NAME:.metadata.name,ID:.status.id,CLASSES:.spec.ingress.ingressClasses" (len $ids)) }}
{{- else }}
{{- fail "apig.existingId is required: no APIG gateway was found to adopt. Either the cluster has none (set apig.create=true to provision one), or this is an offline render (helm template/lint cannot look up the cluster — pass the id explicitly, or render with --dry-run=server)." }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Name of the APIGInstance object the Ingresses bind to.
  create=true  -> the CR this chart renders, <release>-apig
  create=false -> the CR the platform already made for the adopted gateway, which it names
                  <instance-id>-apig-instance
*/}}
{{- define "dataverse-rerun.apig.instanceObjectName" -}}
{{- if .Values.apig.create }}
{{- printf "%s-apig" (include "dataverse-rerun.fullname" .) }}
{{- else }}
{{- printf "%s-apig-instance" (include "dataverse-rerun.apig.resolvedId" .) }}
{{- end }}
{{- end -}}

{{/*
Ingress class. create=false: resolved from the cluster — the adopted gateway's APIGInstance
reports the platform id in status.id (spec.id only when it was itself adopted), and declares its
classes in spec.ingress.ingressClasses. lookup is live during install/upgrade (and template
--dry-run=server), and returns nothing when rendering offline — hence the explicit-value escape
hatch and the hard error, rather than a default that would leave the Ingress silently unclaimed.
*/}}
{{- define "dataverse-rerun.apig.ingressClassName" -}}
{{- if .Values.apig.ingressClassName }}
{{- .Values.apig.ingressClassName }}
{{- else if .Values.apig.create }}
{{- printf "%s-apig" (include "dataverse-rerun.fullname" .) }}
{{- else }}
{{- $resolvedId := include "dataverse-rerun.apig.resolvedId" . }}
{{- $found := "" }}
{{- range (lookup "loadbalancer.vke.volcengine.com/v1beta1" "APIGInstance" "" "").items }}
{{- if or (eq (dig "status" "id" "" .) $resolvedId) (eq (dig "spec" "id" "" .) $resolvedId) }}
{{- $found = dig "spec" "ingress" "ingressClasses" (list) . | first | default "" }}
{{- end }}
{{- end }}
{{- if $found }}
{{- $found }}
{{- else }}
{{- fail (printf "could not resolve the ingress class for gateway id %q: no APIGInstance in the cluster reports this id (or it declares no ingress classes).\nDuring a real install/upgrade this means the id is wrong — list the gateways:\n  kubectl get apiginstance -A -o custom-columns=NAME:.metadata.name,ID:.status.id,CLASSES:.spec.ingress.ingressClasses\nWhen rendering offline (helm template/lint), the cluster is not reachable — render with --dry-run=server, or set apig.ingressClassName explicitly." $resolvedId) }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
The one host every route in this chart shares — which is what puts the viewer and the catalog on a
single public domain.
*/}}
{{- define "dataverse-rerun.apig.host" -}}
{{- default (printf "%s-web.apig.internal" (include "dataverse-rerun.fullname" .)) .Values.apig.host }}
{{- end -}}

{{/*
Binding annotations, derived from existingId. Empty until the gateway has an id — which for
create=true is only true after the gateway finishes provisioning.
*/}}
{{- define "dataverse-rerun.apig.annotations" -}}
{{- with .Values.apig.annotations }}
{{- toYaml . }}
{{- end }}
{{- if not .Values.apig.create }}
ingress.vke.volcengine.com/apig-instance-name: {{ include "dataverse-rerun.apig.instanceObjectName" . | quote }}
ingress.vke.volcengine.com/loadbalancer-id: {{ include "dataverse-rerun.apig.resolvedId" . | quote }}
{{- end }}
{{- end -}}

{{/*
Fail fast on the combinations that cannot work, so the error names the missing value instead of
surfacing later as an Ingress that never gets an address.
*/}}
{{- define "dataverse-rerun.apig.validate" -}}
{{- if .Values.apig.enabled }}
{{- if not .Values.web.basicAuth.enabled }}
{{- fail "web.basicAuth.enabled=true is required when publishing the viewer through APIG: the gateway does not authenticate (a gateway-level JWT would make the pages unopenable in a browser), so turning it off would put an open viewer on the public internet. Set apig.enabled=false for a private-network deployment." }}
{{- end }}
{{- if not .Values.catalog.tokenAuth.enabled }}
{{- fail "catalog.tokenAuth.enabled=true is required when publishing the catalog through APIG: its HTTP and gRPC routes share the public domain, and without token auth anyone who finds it can register and read datasets. Set apig.enabled=false for a private-network deployment." }}
{{- end }}
{{- if .Values.apig.create }}
{{- if not .Values.apig.subnetIds }}
{{- fail "apig.subnetIds is required when apig.create=true: the new gateway needs a subnet in this cluster's VPC. For HA prefer two subnets in different availability zones." }}
{{- end }}
{{- if .Values.apig.existingId }}
{{- fail "apig.existingId must be empty when apig.create=true. The provisioned gateway's id is reported in the APIGInstance's status.id and the Ingresses bind by ingress class, so nothing needs it back. Setting it writes spec.id, which is immutable — the admission webhook then rejects every upgrade with 'spec.id: Forbidden: forbidden to update'. Use existingId only with apig.create=false." }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}
