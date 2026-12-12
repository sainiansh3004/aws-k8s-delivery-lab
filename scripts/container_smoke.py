"""Smoke test executed INSIDE the app container (stdlib only).

Used by the Jenkinsfile:  docker exec -i <container> python - < scripts/container_smoke.py
"""

import json
import sys
import time
import urllib.request

BASE = "http://127.0.0.1:8000"


def get(path: str, timeout: float = 5.0) -> bytes:
    with urllib.request.urlopen(BASE + path, timeout=timeout) as response:
        return response.read()


for attempt in range(1, 31):
    try:
        get("/healthz", timeout=2)
        print(f"/healthz OK (attempt {attempt})")
        break
    except Exception:  # noqa: BLE001 - any failure means "not up yet"
        time.sleep(1)
else:
    sys.exit("FAIL: /healthz never became healthy")

body = json.loads(get("/"))
if body.get("service") != "delivery-lab-api":
    sys.exit(f"FAIL: unexpected / response: {body}")
print(f"/ OK (version {body.get('version')})")

if b"http_requests_total" not in get("/metrics"):
    sys.exit("FAIL: /metrics does not expose http_requests_total")
print("/metrics OK")
print("Smoke test passed")
