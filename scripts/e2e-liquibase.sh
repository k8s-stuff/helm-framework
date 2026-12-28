#!/usr/bin/env bash
# Runs the chart's Liquibase migration for real, in the current cluster (CI: a
# throwaway kind cluster): rendering cannot show that an image lacks a JDBC
# driver or that a Job does nothing. Applies the migration Job with everything
# it needs from the test chart, waits for it the way the Deployment does (the
# wait-for-job container), and checks the migrated table in PostgreSQL.
# Extra arguments go to `helm template`.
set -euo pipefail

cd "$(dirname "$0")/../helm/helm-framework-test-template"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

diagnose() {
  echo "::error::The Liquibase migration did not complete, see the logs below."
  kubectl get jobs,pods
  kubectl logs wait-for-job --tail=20 || true
  kubectl logs -l app.kubernetes.io/instance=e2e --all-containers --prefix --tail=60 || true
  exit 1
}

helm dependency update >/dev/null
# The other hook Job and the CA bundle use a placeholder image. Without an
# explicit automount the chart itself has to give wait-for-job its API token.
helm template e2e . \
  --set-json 'jobs=[]' \
  --set appSettings=null \
  --set initContainer.caBundle.enabled=false \
  --set serviceAccount.automount=null \
  --set liquibase.database.url=jdbc:postgresql://postgres:5432/app \
  --set liquibase.database.userName=app \
  --set liquibase.database.password=e2e \
  "$@" >"$work/all.yaml"

yq 'select(.kind == "ServiceAccount"
  or (.metadata.name | test("-wait-for-jobs$"))
  or (.metadata.name | test("-liquibase(-|$)")))' "$work/all.yaml" >"$work/migration.yaml"
yq 'select(.kind == "Deployment") | .spec.template.spec' "$work/all.yaml" >"$work/pod-spec.yaml"
yq '{
  "apiVersion": "v1", "kind": "Pod", "metadata": {"name": "wait-for-job"},
  "spec": {
    "restartPolicy": "Never",
    "serviceAccountName": .serviceAccountName,
    "automountServiceAccountToken": .automountServiceAccountToken,
    "containers": [.initContainers[] | select(.name == "wait-for-job")]
  }}' "$work/pod-spec.yaml" >"$work/wait.yaml"

kubectl run postgres --image=postgres:17-alpine --port=5432 --expose \
  --env=POSTGRES_DB=app --env=POSTGRES_USER=app --env=POSTGRES_PASSWORD=e2e
kubectl wait --for=condition=Ready pod/postgres --timeout=120s
timeout 60 bash -c 'until kubectl exec postgres -- pg_isready -q -h 127.0.0.1 -U app; do sleep 1; done'

kubectl apply -f "$work/migration.yaml"
kubectl apply -f "$work/wait.yaml"
phase=
for _ in {1..90}; do
  phase=$(kubectl get pod wait-for-job -o jsonpath='{.status.phase}')
  [[ $phase == Succeeded || $phase == Failed ]] && break
  sleep 2
done
[[ $phase == Succeeded ]] || diagnose

kubectl exec postgres -- psql -h 127.0.0.1 -U app -d app -v ON_ERROR_STOP=1 \
  -c 'SELECT id, filename, exectype FROM databasechangelog' \
  -c 'SELECT count(*) FROM helm_framework_smoke' || diagnose
echo "The migration ran and the wait-for-job container saw it complete."
