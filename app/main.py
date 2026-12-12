"""Small HTTP API used to demonstrate CI/CD, Kubernetes deploys and alerting.

Endpoints
  GET /         service info (supports fault injection for alert demos)
  GET /healthz  liveness probe
  GET /readyz   readiness probe
  GET /metrics  Prometheus metrics

Fault injection (environment variables, both default to 0)
  CHAOS_ERROR_RATE  fraction of "/" requests that return HTTP 500 (0.0 - 1.0)
  CHAOS_LATENCY_MS  extra delay added to every "/" request (0 - 5000 ms)
"""

import asyncio
import os
import random
import time

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

SERVICE_NAME = "delivery-lab-api"
APP_VERSION = os.getenv("APP_VERSION", "dev")

REQUESTS = Counter(
    "http_requests_total",
    "HTTP requests handled, by route template and status code.",
    ["method", "path", "status"],
)
LATENCY = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency in seconds, by route template.",
    ["method", "path"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0),
)

app = FastAPI(title=SERVICE_NAME, version=APP_VERSION)


def _env_float(name: str, low: float, high: float) -> float:
    """Read a float from the environment, clamped to [low, high]. Bad values become 0."""
    try:
        value = float(os.getenv(name, "0"))
    except ValueError:
        return 0.0
    return min(max(value, low), high)


@app.middleware("http")
async def record_metrics(request: Request, call_next):
    start = time.perf_counter()
    status = 500  # recorded if the handler raises
    try:
        response = await call_next(request)
        status = response.status_code
        return response
    finally:
        # Label by route template ("/items/{id}"), never the raw URL, so random
        # 404 paths cannot explode metric cardinality.
        route = request.scope.get("route")
        path = getattr(route, "path", "unmatched")
        REQUESTS.labels(request.method, path, str(status)).inc()
        LATENCY.labels(request.method, path).observe(time.perf_counter() - start)


@app.get("/")
async def root():
    delay_ms = _env_float("CHAOS_LATENCY_MS", 0.0, 5000.0)
    if delay_ms:
        await asyncio.sleep(delay_ms / 1000)
    if random.random() < _env_float("CHAOS_ERROR_RATE", 0.0, 1.0):
        return JSONResponse(
            status_code=500,
            content={"error": "injected failure (CHAOS_ERROR_RATE)"},
        )
    return {
        "service": SERVICE_NAME,
        "version": APP_VERSION,
        "message": "Deployed by Terraform + GitHub Actions + k3s",
    }


@app.get("/healthz")
async def healthz():
    return {"status": "ok"}


@app.get("/readyz")
async def readyz():
    return {"status": "ready"}


@app.get("/metrics")
async def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
