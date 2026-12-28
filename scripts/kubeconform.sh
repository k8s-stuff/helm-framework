#!/usr/bin/env bash
# Validates the manifests on stdin with kubeconform. Schemas come from
# raw.githubusercontent.com, which often answers 429 to shared CI runners: they
# are kept in $KUBECONFORM_CACHE, and failed downloads are retried. Invalid
# manifests fail at once.
set -euo pipefail

kubeconform=${KUBECONFORM:-kubeconform}
cache=${KUBECONFORM_CACHE:-.kubeconform-cache}
mkdir -p "$cache"
manifests=$(cat)

for delay in ${KUBECONFORM_RETRY_DELAYS:-10 20 40 60} last; do
  status=0
  output=$("$kubeconform" -strict -summary -cache "$cache" \
    -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    <<<"$manifests" 2>&1) || status=$?
  echo "$output"
  if [[ $status -eq 0 || $delay == last ]] ||
    grep -q 'is invalid' <<<"$output" ||
    ! grep -q 'failed downloading schema' <<<"$output"; then
    exit "$status"
  fi
  echo "Schema download failed, retrying in ${delay}s"
  sleep "$delay"
done
