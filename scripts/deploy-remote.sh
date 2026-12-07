#!/usr/bin/env bash
set -Eeuo pipefail

: "${DEPLOY_IMAGE:?DEPLOY_IMAGE must be set to the fully qualified image reference}"
APP_NAME="devops-task-service"
CANDIDATE="${APP_NAME}-candidate"
APP_PORT="${APP_PORT:-8080}"
CANDIDATE_PORT="${CANDIDATE_PORT:-18081}"

if [[ ! "$DEPLOY_IMAGE" =~ ^ghcr\.io/[a-z0-9_.-]+/[a-z0-9_.-]+:[a-zA-Z0-9_.-]+$ ]]; then
  echo "Invalid deployment image reference" >&2
  exit 2
fi

previous_image=""
if docker container inspect "$APP_NAME" >/dev/null 2>&1; then
  previous_image="$(docker inspect --format '{{.Config.Image}}' "$APP_NAME")"
fi

echo "Pulling candidate image $DEPLOY_IMAGE"
docker pull "$DEPLOY_IMAGE"
docker rm -f "$CANDIDATE" >/dev/null 2>&1 || true
docker run -d --name "$CANDIDATE" --restart=no -p "127.0.0.1:${CANDIDATE_PORT}:8080" "$DEPLOY_IMAGE" >/dev/null

candidate_ok=false
for _ in {1..20}; do
  if curl --fail --silent --show-error "http://127.0.0.1:${CANDIDATE_PORT}/health" >/dev/null; then
    candidate_ok=true
    break
  fi
  sleep 3
done
if [[ "$candidate_ok" != true ]]; then
  docker logs "$CANDIDATE" || true
  docker rm -f "$CANDIDATE" >/dev/null 2>&1 || true
  echo "Candidate health check failed; active service was not changed" >&2
  exit 1
fi

docker rm -f "$CANDIDATE" >/dev/null
if docker container inspect "$APP_NAME" >/dev/null 2>&1; then
  docker rm -f "$APP_NAME" >/dev/null
fi
docker run -d --name "$APP_NAME" --restart=unless-stopped -p "0.0.0.0:${APP_PORT}:8080" "$DEPLOY_IMAGE" >/dev/null

active_ok=false
for _ in {1..20}; do
  if curl --fail --silent --show-error "http://127.0.0.1:${APP_PORT}/health" >/dev/null; then
    active_ok=true
    break
  fi
  sleep 3
done
if [[ "$active_ok" != true ]]; then
  docker logs "$APP_NAME" || true
  docker rm -f "$APP_NAME" >/dev/null 2>&1 || true
  if [[ -n "$previous_image" ]]; then
    echo "Deployment health check failed; rolling back to $previous_image" >&2
    docker run -d --name "$APP_NAME" --restart=unless-stopped -p "0.0.0.0:${APP_PORT}:8080" "$previous_image" >/dev/null
    for _ in {1..20}; do
      if curl --fail --silent --show-error "http://127.0.0.1:${APP_PORT}/health" >/dev/null; then
        echo "Rollback health check passed"
        exit 1
      fi
      sleep 3
    done
    echo "Rollback health check also failed" >&2
  else
    echo "No prior container image was found; unable to roll back" >&2
  fi
  exit 1
fi

echo "Deployment health check passed for $DEPLOY_IMAGE"
