#!/usr/bin/env bash
# Package this repo's Helm charts and push them to the Volcengine OCI registry.
#
#   bash deploy/publish_charts.sh                    # package, log in, push both charts
#   DRY_RUN=1 bash deploy/publish_charts.sh          # package + lint only, no login, no push
#   CHARTS="dataverse-rerun" bash deploy/publish_charts.sh # restrict to one chart
#
# The repo ships two charts, both under deploy/helm:
#   dataverse-rerun       the always-on cloud deployment: ReRun (web viewer +
#                         catalog server) plus its APIG gateway
#   rerun-native-session   the on-demand native-viewer session (one release per user)
#
# Everything deployment-specific comes from the environment, so this file holds no
# registry coordinates and no credentials:
#   HELM_REGISTRY_HOST       registry hostname, e.g. example.cr.volces.com
#   HELM_REGISTRY_NAMESPACE   namespace the charts are pushed under
#   HELM_REGISTRY_USERNAME   robot account      (not needed for DRY_RUN)
#   HELM_REGISTRY_PASSWORD   its password       (not needed for DRY_RUN)
#
# Optional:
#   CHARTS                   space-separated chart directory names under deploy/helm
#                            (default: all of them)
#   HELM_VERSION             helm to fetch when the runner has none (default: latest)
#   ALLOW_OVERWRITE=1        push without asking the registry first: replaces a version already
#                            published with different content, and pushes even when the
#                            registry will not say whether it is (both normally errors — see below)
#
# Nothing here needs root or a package manager. The CI image runs as nobody on a
# release old enough that its package sources are gone, so the only things
# assumed present are bash, curl and tar.

set -euo pipefail

# Checked before anything else: a missing coordinate is a configuration error, and
# failing here costs nothing, whereas failing after the helm download wastes the
# whole setup. DRY_RUN needs these too, since it reports the push target.
: "${HELM_REGISTRY_HOST:?Set HELM_REGISTRY_HOST, the registry hostname (e.g. example.cr.volces.com).}"
: "${HELM_REGISTRY_NAMESPACE:?Set HELM_REGISTRY_NAMESPACE, the namespace the charts are pushed under.}"
registry="${HELM_REGISTRY_HOST}"
namespace="${HELM_REGISTRY_NAMESPACE}"

# Resolve from the script's own location so the working directory does not matter.
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
helm_dir="deploy/helm"

# Default to every chart directory in deploy/helm, so a chart added later is
# published without touching this script. Sorted for a stable, readable log.
if [[ -n "${CHARTS:-}" ]]; then
  read -r -a charts <<<"${CHARTS}"
else
  charts=()
  for dir in "${helm_dir}"/*/; do
    [[ -f "${dir}Chart.yaml" ]] && charts+=("$(basename -- "${dir}")")
  done
fi
[[ ${#charts[@]} -gt 0 ]] || { echo "error: no charts found under ${helm_dir}" >&2; exit 1; }

# helm lint refuses a chart whose `required` values are unset, and each chart
# demands a different set. These are lint-only placeholders — the real values come
# from the deploy-time values file, never from here.
lint_args_for() {
  case "$1" in
    dataverse-rerun)
      echo "--set image.rerun=ci-lint/rerun:ci-lint" \
           "--set apig.existingId=ci-lint --set apig.ingressClassName=ci-lint" \
           "--set secrets.existingSecret=ci-lint"
      ;;
    rerun-native-session)
      echo "--set image.rerun=ci-lint/rerun:ci-lint --set existingPasswordSecret=ci-lint"
      ;;
    *) echo "" ;;
  esac
}

echo "=== environment ==="
echo "user:   $(id -un 2>/dev/null || echo unknown) (uid $(id -u))"
echo "os:     $(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}" || uname -s) $(uname -m)"
echo "helm:   $(command -v helm >/dev/null 2>&1 && helm version --short 2>&1 || echo MISSING)"
echo "curl:   $(command -v curl || echo MISSING)"
echo "tar:    $(command -v tar || echo MISSING)"
echo "charts: ${charts[*]}"
echo "==================="

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# helm ships a statically linked binary, so unpacking it into the work directory
# needs no privileges — the only option available here, since the runner is
# nobody, sudo cannot elevate, and there is no usable package source.
if ! command -v helm >/dev/null 2>&1; then
  case "$(uname -m)" in
    x86_64 | amd64) helm_arch=amd64 ;;
    aarch64 | arm64) helm_arch=arm64 ;;
    *) echo "error: unsupported architecture $(uname -m)" >&2; exit 1 ;;
  esac
  helm_os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  helm_version="${HELM_VERSION:-$(curl -fsSL --max-time 30 https://get.helm.sh/helm-latest-version 2>/dev/null || echo v4.2.4)}"
  helm_url="https://get.helm.sh/helm-${helm_version}-${helm_os}-${helm_arch}.tar.gz"

  echo "helm missing, fetching ${helm_url}"
  mkdir -p "${work}/helm"
  curl -fsSL --max-time 300 "${helm_url}" | tar -xz -C "${work}/helm" ||
    { echo "error: could not download helm from ${helm_url}" >&2; exit 1; }
  export PATH="${work}/helm/${helm_os}-${helm_arch}:${PATH}"

  command -v helm >/dev/null 2>&1 ||
    { echo "error: helm still not on PATH after unpacking" >&2; exit 1; }
  echo "helm ready: $(helm version --short 2>&1)"
fi

# Lint and package every chart before pushing any of them: a chart that fails to
# build should not leave half the set published, since the two are deployed
# together and a partial push is worse than no push at all.
# Each chart is packaged into its own otherwise empty directory, so its package is
# simply whatever lands there.
packages=()
for chart in "${charts[@]}"; do
  chart_dir="${helm_dir}/${chart}"
  [[ -f "${chart_dir}/Chart.yaml" ]] ||
    { echo "error: ${chart_dir}/Chart.yaml not found" >&2; exit 1; }

  echo "=== packaging ${chart} ==="
  # Word splitting is what carries the per-chart --set flags here, hence no quotes.
  # shellcheck disable=SC2046
  helm lint "${chart_dir}" $(lint_args_for "${chart}")
  # `helm lint` is not enough on its own: on Helm 4 an unset `required` / a `fail`
  # only logs at INFO and lint still exits 0, and `helm package` never renders the
  # templates at all. So render here too — helm template exits non-zero on those,
  # which is what actually keeps a chart that cannot build out of the registry.
  # shellcheck disable=SC2046
  helm template "${chart}" "${chart_dir}" $(lint_args_for "${chart}") >/dev/null
  mkdir -p "${work}/pkg/${chart}"
  helm package "${chart_dir}" --destination "${work}/pkg/${chart}"
  package="$(echo "${work}/pkg/${chart}"/*.tgz)"
  # Name and version are taken from the package — that is, as helm itself parsed Chart.yaml,
  # which is also what helm push tags the chart with. Grepping Chart.yaml would keep YAML
  # quoting: `version: "2.0.0"` reads as "2.0.0", quotes included, which names no tag, so the
  # already-published check below would miss and the push would overwrite. The archive's
  # top-level directory is the chart name, and the file is <name>-<version>.tgz; with the name
  # known, the version is unambiguous even with a prerelease tag (split on dashes alone,
  # dataverse-rerun-0.5.0-rc.1.tgz could as well be dataverse-rerun-0.5.0 at version rc.1).
  entries="$(tar -tzf "${package}")"
  cname="${entries%%/*}"
  cfile="${package##*/}"
  [[ "${cfile}" == "${cname}-"*.tgz ]] ||
    { echo "error: cannot read the chart version from ${cfile} (chart name ${cname})" >&2; exit 1; }
  cver="${cfile#"${cname}-"}"
  cver="${cver%.tgz}"
  packages+=("${cname}|${cver}|${package}")
done

if [[ "${DRY_RUN:-0}" == "1" ]]; then
  for entry in "${packages[@]}"; do
    IFS='|' read -r name version package <<< "${entry}"
    echo "dry run: would push ${name} ${version} (${package##*/}) to oci://${registry}/${namespace}"
  done
  exit 0
fi

: "${HELM_REGISTRY_USERNAME:?Set HELM_REGISTRY_USERNAME (registry robot account).}"
: "${HELM_REGISTRY_PASSWORD:?Set HELM_REGISTRY_PASSWORD.}"

# Keep the login in a throwaway config: the default ~/.config/helm would leave
# the robot credentials on a reused CI runner for the next job to find. One login
# covers every push below, since all charts go to the same registry.
config="${work}/registry.json"
printf '%s' "${HELM_REGISTRY_PASSWORD}" |
  helm registry login "${registry}" --username "${HELM_REGISTRY_USERNAME}" \
    --password-stdin --registry-config "${config}"

# Whether a chart version is already in the registry: prints present or absent. Only a definite
# "not found" counts as absent. Any other failure — a 5xx, a timeout, missing or refused
# credentials — says nothing about the chart, and taking it for absent would send the push ahead
# to overwrite whatever is there; so it prints helm's error and returns non-zero instead.
# helm reports a missing tag and a missing repository alike as `<ref>: not found`, whereas an
# auth failure can read `basic credential not found` — hence the colon in the match.
published_state() {
  local ref="$1" version="$2" err
  if err="$(helm show chart "${ref}" --version "${version}" --registry-config "${config}" 2>&1 >/dev/null)"; then
    echo present
  elif grep -qE ': not found$' <<<"${err}"; then
    echo absent
  else
    echo "error: cannot tell whether ${ref##*/} ${version} is already published:" >&2
    printf '       %s\n' "${err}" >&2
    echo "       Retry once the registry answers, or set ALLOW_OVERWRITE=1 to push without asking." >&2
    return 1
  fi
}

# Republishing the SAME chart under the SAME version is what CI does on every commit that did
# not touch a chart, so it must not be an error. Publishing DIFFERENT content under a version
# already taken is the thing worth stopping for: helm push overwrites without complaint, and two
# different charts then answer to one number with no way to tell them apart afterwards. So the
# check is on content, not on presence.
# Every chart is checked before any is pushed, and a conflict — or a chart whose state the
# registry will not tell — stops the run with nothing pushed: as with packaging above, the charts
# are deployed together, and half the set published is worse than none of it. The check still
# runs over every chart, so one run reports every problem.
to_push=()
problems=0
for entry in "${packages[@]}"; do
  IFS='|' read -r name version package <<< "${entry}"
  ref="oci://${registry}/${namespace}/${name}"

  if [[ "${ALLOW_OVERWRITE:-0}" == "1" ]]; then
    to_push+=("${entry}")
    continue
  fi
  if ! state="$(published_state "${ref}" "${version}")"; then
    problems=$((problems + 1))
    continue
  fi
  if [[ "${state}" == absent ]]; then
    to_push+=("${entry}")
    continue
  fi

  # Compare extracted trees rather than digests: `helm package` records file mtimes, so
  # repackaging the same source yields a different byte stream and a different digest.
  cmp_dir="${work}/cmp/${name}"
  mkdir -p "${cmp_dir}/remote" "${cmp_dir}/local"
  if helm pull "${ref}" --version "${version}" -d "${cmp_dir}/remote" \
       --registry-config "${config}" >/dev/null 2>&1 &&
     tar -xzf "${cmp_dir}/remote"/*.tgz -C "${cmp_dir}/remote" &&
     tar -xzf "${package}" -C "${cmp_dir}/local" &&
     diff -r "${cmp_dir}/remote/${name}" "${cmp_dir}/local/${name}" >/dev/null 2>&1; then
    echo "${name} ${version} is already published and identical — nothing to do."
    continue
  fi
  echo "error: ${name} ${version} is already in the registry, with DIFFERENT content." >&2
  echo "       Bump version: in ${helm_dir}/${name}/Chart.yaml, or set ALLOW_OVERWRITE=1" >&2
  echo "       if you really mean to replace what is published." >&2
  problems=$((problems + 1))
done

if [[ "${problems}" -gt 0 ]]; then
  echo "error: nothing was pushed — ${problems} chart(s) above need attention first." >&2
  exit 1
fi

# Checked rather than looped over as is: expanding an empty array under `set -u` is an error
# before bash 4.4, and "every chart already published" is the common case.
if [[ ${#to_push[@]} -eq 0 ]]; then
  echo "Every chart is already published — nothing to push."
  exit 0
fi
for entry in "${to_push[@]}"; do
  IFS='|' read -r name version package <<< "${entry}"
  # helm push reports the pushed reference and its digest on success.
  echo "=== pushing ${package##*/} ==="
  helm push "${package}" "oci://${registry}/${namespace}" --registry-config "${config}"
done
