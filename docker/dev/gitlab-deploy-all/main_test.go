package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestDeploy(t *testing.T) {
	tests := []struct {
		name, status, ref, wantError string
		missing, poll                bool
	}{
		{name: "success", status: "success"},
		{name: "dev branch", status: "success", ref: "dev"},
		{name: "failed", status: "failed", wantError: "did not complete"},
		{name: "missing downstream", status: "success", missing: true, wantError: "missing successful downstream jobs"},
		{name: "invalid branch", status: "success", ref: "feature", wantError: "coordinator branch"},
		{name: "polling", status: "success", poll: true},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			var calls []string
			handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Header.Get("PRIVATE-TOKEN") != "test-token" {
					t.Error("missing access token")
				}
				calls = append(calls, r.Method+" "+r.URL.EscapedPath())
				w.Header().Set("Content-Type", "application/json")
				var data any
				switch r.Method + " " + r.URL.EscapedPath() {
				case "GET /api/v4/projects/group%2Fbuild":
					data = project{ID: 42, DefaultBranch: "master"}
				case "POST /api/v4/projects/42/pipeline":
					var got pipelineRequest
					if err := json.NewDecoder(r.Body).Decode(&got); err != nil {
						t.Error(err)
					}
					ref := tc.ref
					if ref == "" {
						ref = "master"
					}
					if got.Ref != ref || len(got.Variables) != 1 || got.Variables[0] != (variable{"DEPLOY_ALL", "true", "env_var"}) {
						t.Errorf("unexpected pipeline request: %+v", got)
					}
					status := tc.status
					if tc.poll {
						status = "running"
					}
					data = pipeline{ID: 100, Status: status}
				case "GET /api/v4/projects/42/pipelines/100":
					data = pipeline{ID: 100, Status: tc.status}
				case "GET /api/v4/projects/42/pipelines/100/bridges":
					if r.URL.Query().Get("per_page") != "100" {
						t.Error("wrong page size")
					}
					jobs := []bridge{}
					for _, s := range []string{"users", "auth", "messages", "files", "stickers", "frontend"} {
						if tc.missing && s == "frontend" {
							continue
						}
						jobs = append(jobs, bridge{Name: "deploy-all:" + s, Status: "success"})
					}
					data = jobs
				default:
					t.Errorf("unexpected request: %s %s", r.Method, r.URL)
					http.NotFound(w, r)
					return
				}
				if err := json.NewEncoder(w).Encode(data); err != nil {
					t.Error(err)
				}
			})
			server := httptest.NewServer(handler)
			defer server.Close()
			cfg := options{
				base: server.URL, project: "group/build", token: "test-token",
				ref: tc.ref, timeout: time.Second, interval: time.Millisecond,
			}
			var out bytes.Buffer
			err := deploy(context.Background(), cfg, &out)
			if tc.wantError == "" {
				if err != nil {
					t.Fatal(err)
				}
				if !strings.Contains(out.String(), "All CI/CD stages completed") {
					t.Error("missing success output")
				}
			} else if err == nil || !strings.Contains(err.Error(), tc.wantError) {
				t.Fatalf("want error %q, got %v", tc.wantError, err)
			}
			if strings.Contains(out.String(), cfg.token) {
				t.Error("token leaked to output")
			}
			if tc.ref == "feature" && len(calls) != 1 {
				t.Errorf("invalid ref triggered pipeline: %v", calls)
			}
			if tc.poll && len(calls) != 4 {
				t.Errorf("expected a poll request, got %v", calls)
			}
		})
	}
}

func TestWaitTimeout(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			json.NewEncoder(w).Encode(pipeline{ID: 100, Status: "running"})
		} else {
			json.NewEncoder(w).Encode(project{ID: 42, DefaultBranch: "main"})
		}
	}))
	defer server.Close()
	cfg := options{
		base: server.URL, project: "group/build", token: "test-token",
		timeout: 25 * time.Millisecond, interval: time.Second,
	}
	err := deploy(context.Background(), cfg, &bytes.Buffer{})
	if err == nil || !strings.Contains(err.Error(), "wait timed out") {
		t.Fatalf("expected timeout, got %v", err)
	}
}

func TestNoRedirect(t *testing.T) {
	hit := make(chan struct{}, 1)
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hit <- struct{}{}
	}))
	defer target.Close()
	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, target.URL, http.StatusFound)
	}))
	defer source.Close()
	var result project
	err := newAPI(source.URL, "test-token").request(context.Background(), http.MethodGet, "/projects/test", nil, &result)
	if err == nil || !strings.Contains(err.Error(), "HTTP 302") {
		t.Fatalf("expected redirect error, got %v", err)
	}
	select {
	case <-hit:
		t.Fatal("redirect followed")
	default:
	}
}
