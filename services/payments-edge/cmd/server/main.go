package main

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

type config struct {
	Port            string
	Version         string
	ServiceName     string
	FaultInjectRate float64
	FaultLatencyMs  int
}

type metricsRegistry struct {
	mu           sync.Mutex
	serviceName  string
	requests     map[string]uint64
	buckets      []float64
	bucketCounts []uint64
	durationSum  float64
	totalCount   uint64
}

func newMetricsRegistry(serviceName string) *metricsRegistry {
	buckets := []float64{0.05, 0.1, 0.25, 0.5, 1.0}
	return &metricsRegistry{
		serviceName:  serviceName,
		requests:     make(map[string]uint64),
		buckets:      buckets,
		bucketCounts: make([]uint64, len(buckets)+1),
	}
}

func (m *metricsRegistry) observe(method string, status int, dur time.Duration) {
	sec := dur.Seconds()
	key := fmt.Sprintf("%s|%d", method, status)

	m.mu.Lock()
	defer m.mu.Unlock()
	m.requests[key]++
	m.durationSum += sec
	m.totalCount++

	for i, upper := range m.buckets {
		if sec <= upper {
			m.bucketCounts[i]++
		}
	}
	// Prometheus cumulative histograms always include all observations in +Inf
	m.bucketCounts[len(m.buckets)]++
}

func (m *metricsRegistry) renderPrometheus() string {
	m.mu.Lock()
	defer m.mu.Unlock()

	out := "# HELP http_requests_total Total HTTP requests processed by service.\n"
	out += "# TYPE http_requests_total counter\n"
	for key, val := range m.requests {
		var method, status string
		for i := 0; i < len(key); i++ {
			if key[i] == '|' {
				method = key[:i]
				status = key[i+1:]
				break
			}
		}
		out += fmt.Sprintf("http_requests_total{app=%q,method=%q,status=%q} %d\n", m.serviceName, method, status, val)
	}

	out += "# HELP http_request_duration_seconds HTTP request latency histogram.\n"
	out += "# TYPE http_request_duration_seconds histogram\n"
	for i, upper := range m.buckets {
		out += fmt.Sprintf("http_request_duration_seconds_bucket{app=%q,le=\"%g\"} %d\n", m.serviceName, upper, m.bucketCounts[i])
	}
	out += fmt.Sprintf("http_request_duration_seconds_bucket{app=%q,le=\"+Inf\"} %d\n", m.serviceName, m.bucketCounts[len(m.buckets)])
	out += fmt.Sprintf("http_request_duration_seconds_sum{app=%q} %f\n", m.serviceName, m.durationSum)
	out += fmt.Sprintf("http_request_duration_seconds_count{app=%q} %d\n", m.serviceName, m.totalCount)
	return out
}

func loadConfig() config {
	port := envOrDefault("PORT", "8080")
	version := envOrDefault("SERVICE_VERSION", "1.0.0")
	serviceName := envOrDefault("SERVICE_NAME", "payments-edge")

	faultRate := 0.0
	if raw := os.Getenv("FAULT_INJECT_RATE"); raw != "" {
		if v, err := strconv.ParseFloat(raw, 64); err == nil && v >= 0 && v <= 1 {
			faultRate = v
		}
	}

	faultLatency := 0
	if raw := os.Getenv("FAULT_LATENCY_MS"); raw != "" {
		if v, err := strconv.Atoi(raw); err == nil && v >= 0 {
			faultLatency = v
		}
	}

	return config{
		Port:            port,
		Version:         version,
		ServiceName:     serviceName,
		FaultInjectRate: faultRate,
		FaultLatencyMs:  faultLatency,
	}
}

func envOrDefault(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func cryptoRandFloat64() float64 {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		return 0.5
	}
	u := binary.BigEndian.Uint64(b[:]) >> 11
	return float64(u) / (1 << 53)
}

func buildMux(cfg config, reg *metricsRegistry, ready *atomic.Bool) http.Handler {
	mux := http.NewServeMux()

	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"status":"alive"}`))
	})

	mux.HandleFunc("/readyz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if !ready.Load() {
			w.WriteHeader(http.StatusServiceUnavailable)
			_, _ = w.Write([]byte(`{"status":"draining"}`))
			return
		}
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"status":"ready"}`))
	})

	mux.HandleFunc("/metrics", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain; version=0.0.4")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(reg.renderPrometheus()))
	})

	mux.HandleFunc("/api/v1/payments/quote", func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		status := http.StatusOK
		defer func() {
			reg.observe(r.Method, status, time.Since(start))
		}()

		if cfg.FaultLatencyMs > 0 {
			time.Sleep(time.Duration(cfg.FaultLatencyMs) * time.Millisecond)
		}

		if cfg.FaultInjectRate > 0 && cryptoRandFloat64() < cfg.FaultInjectRate {
			status = http.StatusServiceUnavailable
			w.Header().Set("Content-Type", "application/problem+json")
			w.WriteHeader(status)
			_ = json.NewEncoder(w).Encode(map[string]any{
				"type":    "https://idp.example.com/errors/upstream-timeout",
				"title":   "Payment Gateway Unavailable",
				"status":  status,
				"detail":  "Simulated canary fault triggered for SLO verification",
				"version": cfg.Version,
			})
			return
		}

		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"quoteId":  fmt.Sprintf("qt-%d", time.Now().UnixNano()),
			"currency": "USD",
			"feeBps":   29,
			"version":  cfg.Version,
		})
	})

	return mux
}

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	cfg := loadConfig()
	reg := newMetricsRegistry(cfg.ServiceName)

	var ready atomic.Bool
	ready.Store(true)

	srv := &http.Server{
		Addr:              ":" + cfg.Port,
		Handler:           buildMux(cfg, reg, &ready),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	go func() {
		logger.Info("starting microservice",
			"service", cfg.ServiceName,
			"version", cfg.Version,
			"port", cfg.Port,
			"faultInjectRate", cfg.FaultInjectRate,
		)
		if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			logger.Error("server crashed", "error", err)
			os.Exit(1)
		}
	}()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop

	logger.Info("graceful shutdown initiated")
	ready.Store(false)

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(ctx); err != nil {
		logger.Error("forced shutdown", "error", err)
	}
}
