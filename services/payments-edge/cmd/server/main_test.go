package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

func TestHealthAndReadyEndpoints(t *testing.T) {
	cfg := config{ServiceName: "payments-edge", Version: "1.0.0"}
	reg := newMetricsRegistry(cfg.ServiceName)
	var ready atomic.Bool
	ready.Store(true)

	h := buildMux(cfg, reg, &ready)

	req := httptest.NewRequest(http.MethodGet, "/readyz", nil)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 when ready, got %d", rec.Code)
	}

	ready.Store(false)
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 when draining, got %d", rec.Code)
	}
}

func TestQuoteAndPrometheusMetrics(t *testing.T) {
	cfg := config{ServiceName: "payments-edge", Version: "1.0.0", FaultInjectRate: 0.0}
	reg := newMetricsRegistry(cfg.ServiceName)
	var ready atomic.Bool
	ready.Store(true)

	h := buildMux(cfg, reg, &ready)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/payments/quote", nil)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK, got %d", rec.Code)
	}

	mReq := httptest.NewRequest(http.MethodGet, "/metrics", nil)
	mRec := httptest.NewRecorder()
	h.ServeHTTP(mRec, mReq)
	body := mRec.Body.String()
	if !strings.Contains(body, `http_requests_total{app="payments-edge",method="POST",status="200"} 1`) {
		t.Fatalf("expected prometheus counter in /metrics output, got:\n%s", body)
	}
}

func TestFaultInjectionTriggers503(t *testing.T) {
	cfg := config{ServiceName: "payments-edge", Version: "1.1.0-faulty", FaultInjectRate: 1.0}
	reg := newMetricsRegistry(cfg.ServiceName)
	var ready atomic.Bool
	ready.Store(true)

	h := buildMux(cfg, reg, &ready)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/payments/quote", nil)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 under 100%% fault injection, got %d", rec.Code)
	}
}

