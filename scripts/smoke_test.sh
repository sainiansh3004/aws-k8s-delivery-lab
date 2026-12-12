#!/usr/bin/env bash
# Post-deploy smoke test. Exits non-zero if the API is not healthy and serving.
# Usage: scripts/smoke_test.sh [BASE_URL]      (default http://127.0.0.1:8080)
set -euo pipefail

BASE_URL=${1:-http://127.0.0.1:8080}
BASE_URL=${BASE_URL%/}
ATTEMPTS=${ATTEMPTS:-30}
SLEEP_SECONDS=${SLEEP_SECONDS:-2}

echo "==> Smoke testing ${BASE_URL}"

for ((i = 1; i <= ATTEMPTS; i++)); do
  if curl -fsS --max-time 3 "${BASE_URL}/healthz" >/dev/null 2>&1; then
    echo "    /healthz OK (attempt ${i})"
    break
  fi
  if ((i == ATTEMPTS)); then
    echo "FAIL: /healthz did not become healthy after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
  sleep "$SLEEP_SECONDS"
done

body=$(curl -fsS --max-time 5 "${BASE_URL}/")
if ! grep -q '"service":"delivery-lab-api"' <<<"$body"; then
  echo "FAIL: unexpected response from /: ${body}" >&2
  exit 1
fi
version=$(sed -E 's/.*"version":"([^"]*)".*/\1/' <<<"$body")
echo "    / OK (version ${version})"

# Capture first, then grep: piping curl into `grep -q` can trip pipefail with SIGPIPE.
metrics=$(curl -fsS --max-time 5 "${BASE_URL}/metrics")
if ! grep -q '^http_requests_total{' <<<"$metrics"; then
  echo "FAIL: /metrics does not expose http_requests_total" >&2
  exit 1
fi
echo "    /metrics OK"

echo "==> Smoke test passed"
