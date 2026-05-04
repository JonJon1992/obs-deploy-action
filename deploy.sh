#!/usr/bin/env bash
# deploy.sh — entrypoint da composite action `obs deploy`.
#
# Espera variáveis de ambiente fornecidas pelo action.yml:
#   OBS_URL                  URL explícita do obs (precedência)
#   OBS_URL_TEMPLATE         template com placeholder {env}
#   OBS_ENVIRONMENT          dev|staging|prod (substitui {env})
#   OBS_API_KEY, SERVICE_NAME, IMAGE_REF, DEPLOY_TIMEOUT, POLL_INTERVAL
#
# Resolução de URL:
#   1. Se OBS_URL definido → usado directamente
#   2. Senão, se OBS_URL_TEMPLATE + OBS_ENVIRONMENT → substitui {env}
#   3. Senão, exit 2
#
# Escreve outputs via $GITHUB_OUTPUT.

set -euo pipefail

OBS_URL="${OBS_URL:-}"
OBS_URL_TEMPLATE="${OBS_URL_TEMPLATE:-}"
OBS_ENVIRONMENT="${OBS_ENVIRONMENT:-}"

if [ -z "${OBS_URL}" ]; then
  if [ -n "${OBS_URL_TEMPLATE}" ] && [ -n "${OBS_ENVIRONMENT}" ]; then
    OBS_URL="${OBS_URL_TEMPLATE//\{env\}/${OBS_ENVIRONMENT}}"
    OBS_URL="${OBS_URL//\{environment\}/${OBS_ENVIRONMENT}}"
    echo "→ Resolved OBS_URL=${OBS_URL} from template (env=${OBS_ENVIRONMENT})"
  else
    echo "✗ obs-url is required (or pair obs-url-template + environment)"
    exit 2
  fi
fi

: "${OBS_API_KEY:?OBS_API_KEY é obrigatório}"
: "${SERVICE_NAME:?SERVICE_NAME é obrigatório}"
: "${IMAGE_REF:?IMAGE_REF é obrigatório}"

DEPLOY_TIMEOUT="${DEPLOY_TIMEOUT:-300}"
POLL_INTERVAL="${POLL_INTERVAL:-5}"

emit() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "$1=$2" >> "$GITHUB_OUTPUT"
  fi
}

resp_file=$(mktemp)
trap 'rm -f "$resp_file" "$active_file" 2>/dev/null || true' EXIT
active_file=$(mktemp)

echo "→ Updating service '${SERVICE_NAME}' to ${IMAGE_REF}"

http_code=$(curl -sS -o "$resp_file" -w '%{http_code}' \
  -X PUT \
  -H "Authorization: Bearer ${OBS_API_KEY}" \
  -H "Content-Type: application/json" \
  --data "{\"image\":\"${IMAGE_REF}\"}" \
  "${OBS_URL}/api/v1/services/${SERVICE_NAME}/image")

if [ "${http_code}" != "200" ]; then
  echo "✗ obs PUT image returned HTTP ${http_code}:"
  cat "$resp_file"
  emit status "error"
  exit 1
fi

image_changed=$(jq -r '.image_changed // false' < "$resp_file")
revision=$(jq -r '.revision // 0' < "$resp_file")
previous_revision=$(jq -r '.previous_revision // 0' < "$resp_file")
deployment_id=$(jq -r '.deployment.id // empty' < "$resp_file")

emit revision "$revision"
emit previous_revision "$previous_revision"
emit deployment_id "$deployment_id"
emit image_changed "$image_changed"

if [ "${image_changed}" != "true" ]; then
  echo "= Image unchanged (already at ${IMAGE_REF}, revision ${revision})."
  emit status "no-op"
  exit 0
fi

echo "✓ Image updated. revision=${revision} previous=${previous_revision} deployment_id=${deployment_id:-<none>}"

if [ -z "${deployment_id}" ]; then
  echo "= No deployment record was created (revision did not advance)."
  emit status "no-op"
  exit 0
fi

echo "→ Waiting up to ${DEPLOY_TIMEOUT}s for deployment to settle..."
deadline=$(( $(date +%s) + DEPLOY_TIMEOUT ))

while [ "$(date +%s)" -lt "${deadline}" ]; do
  poll_code=$(curl -sS -o "$active_file" -w '%{http_code}' \
    -H "Authorization: Bearer ${OBS_API_KEY}" \
    "${OBS_URL}/api/v1/services/${SERVICE_NAME}/deployments/active")

  case "${poll_code}" in
    200)
      status=$(jq -r '.status // "unknown"' < "$active_file")
      ratio=$(jq -r '"\(.healthy_replicas // 0)/\(.desired_replicas // 0)"' < "$active_file")
      echo "  · status=${status} replicas=${ratio}"
      case "${status}" in
        completed)
          echo "✓ Deployment completed."
          emit status "completed"
          exit 0
          ;;
        failed|rolled_back)
          echo "✗ Deployment ended in status=${status}."
          jq . "$active_file" || cat "$active_file"
          emit status "${status}"
          exit 1
          ;;
      esac
      ;;
    404)
      echo "✓ No active deployment (already settled)."
      emit status "completed"
      exit 0
      ;;
    *)
      echo "  · poll HTTP ${poll_code}, retrying..."
      ;;
  esac

  sleep "${POLL_INTERVAL}"
done

echo "✗ Timed out after ${DEPLOY_TIMEOUT}s waiting for deployment to settle."
emit status "timeout"
exit 1
