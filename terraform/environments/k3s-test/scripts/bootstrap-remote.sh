#!/usr/bin/env bash
set -euo pipefail

IFS= read -r app_host
IFS= read -r acme_email
IFS= read -r flux_path
IFS= read -r image_automation
IFS= read -r github_token

kubectl() { k3s kubectl "$@"; }

for attempt in {1..60}; do
  if kubectl get nodes >/dev/null 2>&1; then break; fi
  if (( attempt == 60 )); then printf 'K3s did not become ready.\n' >&2; exit 1; fi
  sleep 5
done

for namespace in flux-system ordreflow; do
  kubectl create namespace "$namespace" --dry-run=client -o yaml | kubectl apply -f -
done

kubectl -n flux-system create configmap k3s-test-settings \
  --from-literal=APP_HOST="$app_host" --from-literal=ACME_EMAIL="$acme_email" \
  --dry-run=client -o yaml | kubectl apply -f -

if ! kubectl -n ordreflow get secret ordreflow-secrets >/dev/null 2>&1; then
  install -d -m 700 /root/ordreflow
  admin_password="Admin$(openssl rand -hex 20)Aa1!"
  db_password="$(openssl rand -hex 32)"
  jwt_secret="$(openssl rand -hex 48)"
  kubectl -n ordreflow create secret generic ordreflow-secrets \
    --from-literal=DB_PASSWORD="$db_password" --from-literal=JWT_SECRET="$jwt_secret" \
    --from-literal=ADMIN_EMAIL="$acme_email" --from-literal=ADMIN_PASSWORD="$admin_password" \
    --from-literal=ADMIN_NAME=Administrator
  umask 077
  printf 'ADMIN_EMAIL=%s\nADMIN_PASSWORD=%s\n' "$acme_email" "$admin_password" > /root/ordreflow/admin-credentials
  unset admin_password db_password jwt_secret
fi

if ! command -v flux >/dev/null 2>&1; then
  archive="$(mktemp)"
  arch="$(dpkg --print-architecture)"
  curl -fsSL "https://github.com/fluxcd/flux2/releases/download/v2.9.0/flux_2.9.0_linux_${arch}.tar.gz" -o "$archive"
  tar -xzf "$archive" -C /usr/local/bin flux
  chmod 755 /usr/local/bin/flux
  rm -f "$archive"
fi

export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
export GIT_PASSWORD="$github_token"
unset github_token
flux bootstrap git \
  --url=https://github.com/ordreflow/ordreflow-hosting.git \
  --username=x-access-token --token-auth \
  --branch=main --path="$flux_path" \
  --components-extra=image-reflector-controller,image-automation-controller \
  --version=v2.9.0
unset GIT_PASSWORD

# A successful bootstrap installs Flux, but application reconciliation and
# image automation are asynchronous. Verify both before declaring apply done.
for component in cert-manager issuer ordreflow; do
  kubectl -n flux-system wait "kustomization.kustomize.toolkit.fluxcd.io/$component" \
    --for=condition=Ready --timeout=15m
done
# Only the cluster that owns image automation (images.yaml) has these objects.
# Other clusters follow the digests that cluster commits to k8s/overlays/dev.
if [[ "$image_automation" == "true" ]]; then
  for policy in backend frontend; do
    kubectl -n flux-system wait "imagepolicy.image.toolkit.fluxcd.io/$policy" \
      --for=condition=Ready --timeout=10m
  done
  kubectl -n flux-system wait imageupdateautomation.image.toolkit.fluxcd.io/test \
    --for=condition=Ready --timeout=10m
fi

for attempt in {1..90}; do
  if kubectl -n ordreflow get deployment/api deployment/frontend >/dev/null 2>&1; then break; fi
  if (( attempt == 90 )); then printf 'Flux did not deploy OrdreFlow.\n' >&2; exit 1; fi
  sleep 10
done

kubectl -n ordreflow rollout status statefulset/postgres --timeout=10m
kubectl -n ordreflow rollout status deployment/api --timeout=15m
kubectl -n ordreflow rollout status deployment/frontend --timeout=10m
curl --retry 60 --retry-delay 10 --retry-all-errors --max-time 10 -fsS \
  "https://${app_host}/api/health"
