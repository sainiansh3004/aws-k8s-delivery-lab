from fastapi.testclient import TestClient

from main import SERVICE_NAME, app

client = TestClient(app)


def test_root_returns_service_info(monkeypatch):
    monkeypatch.delenv("CHAOS_ERROR_RATE", raising=False)
    response = client.get("/")
    assert response.status_code == 200
    body = response.json()
    assert body["service"] == SERVICE_NAME
    assert "version" in body


def test_health_and_readiness_probes():
    assert client.get("/healthz").json() == {"status": "ok"}
    assert client.get("/readyz").json() == {"status": "ready"}


def test_metrics_count_requests_by_route():
    client.get("/")
    text = client.get("/metrics").text
    assert 'http_requests_total{method="GET",path="/",status="200"}' in text
    assert "http_request_duration_seconds_bucket" in text


def test_unknown_paths_do_not_create_new_metric_labels():
    assert client.get("/no-such-page-4242").status_code == 404
    text = client.get("/metrics").text
    assert 'path="unmatched",status="404"' in text
    assert "no-such-page-4242" not in text


def test_chaos_error_rate_forces_http_500(monkeypatch):
    monkeypatch.setenv("CHAOS_ERROR_RATE", "1")
    response = client.get("/")
    assert response.status_code == 500
    text = client.get("/metrics").text
    assert 'http_requests_total{method="GET",path="/",status="500"}' in text


def test_invalid_chaos_value_is_ignored(monkeypatch):
    monkeypatch.setenv("CHAOS_ERROR_RATE", "not-a-number")
    assert client.get("/").status_code == 200
