package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"sort"
	"strconv"
	"strings"
	"time"
)

type options struct {
	base, project, token, ref string
	timeout, interval         time.Duration
}

type project struct {
	ID            int    `json:"id"`
	DefaultBranch string `json:"default_branch"`
}

type pipeline struct {
	ID     int    `json:"id"`
	Status string `json:"status"`
	WebURL string `json:"web_url"`
}

type variable struct {
	Key          string `json:"key"`
	Value        string `json:"value"`
	VariableType string `json:"variable_type"`
}

type pipelineRequest struct {
	Ref       string     `json:"ref"`
	Variables []variable `json:"variables"`
}

type bridge struct {
	Name   string `json:"name"`
	Status string `json:"status"`
}

type apiClient struct {
	base, token string
	http        *http.Client
}

func newAPI(base, token string) apiClient {
	return apiClient{base: base, token: token, http: &http.Client{
		Timeout: 30 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}}
}

func (a apiClient) request(ctx context.Context, method, path string, payload, result any) error {
	var body io.Reader
	if payload != nil {
		data, err := json.Marshal(payload)
		if err != nil {
			return err
		}
		body = bytes.NewReader(data)
	}
	req, err := http.NewRequestWithContext(ctx, method, a.base+"/api/v4"+path, body)
	if err != nil {
		return err
	}
	req.Header.Set("PRIVATE-TOKEN", a.token)
	req.Header.Set("Content-Type", "application/json")
	resp, err := a.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("GitLab API HTTP %d; check project path, token and permissions. If creation was attempted, check GitLab before retrying", resp.StatusCode)
	}
	return json.NewDecoder(resp.Body).Decode(result)
}

func deploy(ctx context.Context, cfg options, out io.Writer) error {
	client := newAPI(cfg.base, cfg.token)
	var info project
	if err := client.request(ctx, http.MethodGet, "/projects/"+url.PathEscape(cfg.project), nil, &info); err != nil {
		return err
	}
	ref := cfg.ref
	if ref == "" {
		ref = info.DefaultBranch
	}
	if info.ID <= 0 || info.DefaultBranch == "" {
		return errors.New("GitLab returned an invalid project or empty default branch")
	}
	if ref != info.DefaultBranch && ref != "dev" {
		return errors.New("coordinator branch must be its default branch or dev")
	}
	prefix := "/projects/" + strconv.Itoa(info.ID)
	var run pipeline
	payload := pipelineRequest{Ref: ref, Variables: []variable{{Key: "DEPLOY_ALL", Value: "true", VariableType: "env_var"}}}
	if err := client.request(ctx, http.MethodPost, prefix+"/pipeline", payload, &run); err != nil {
		return err
	}
	if run.ID <= 0 {
		return errors.New("GitLab returned an invalid pipeline ID; check GitLab before retrying")
	}
	fmt.Fprintf(out, "GitLab pipeline #%d: %s\n", run.ID, run.WebURL)
	pipelinePath := fmt.Sprintf("%s/pipelines/%d", prefix, run.ID)
	waitCtx, cancel := context.WithTimeout(ctx, cfg.timeout)
	defer cancel()
	waitError := func(err error) error {
		if errors.Is(waitCtx.Err(), context.DeadlineExceeded) {
			return errors.New("wait timed out; pipeline can still be running in GitLab")
		}
		return err
	}

	current := ""
	for {
		if run.Status != current {
			fmt.Fprintf(out, "Status: %s\n", run.Status)
			current = run.Status
		}
		switch run.Status {
		case "success":
			var jobs []bridge
			if err := client.request(waitCtx, http.MethodGet, pipelinePath+"/bridges?per_page=100", nil, &jobs); err != nil {
				return waitError(err)
			}
			if err := checkBridges(jobs); err != nil {
				return err
			}
			fmt.Fprintln(out, "All CI/CD stages completed.")
			return nil
		case "failed", "canceled", "skipped", "manual":
			return fmt.Errorf("deployment did not complete successfully: %s", run.Status)
		}

		timer := time.NewTimer(cfg.interval)
		select {
		case <-waitCtx.Done():
			timer.Stop()
			return waitError(waitCtx.Err())
		case <-timer.C:
		}
		var next pipeline
		if err := client.request(waitCtx, http.MethodGet, pipelinePath, nil, &next); err != nil {
			return waitError(err)
		}
		if next.ID != run.ID || next.Status == "" {
			return errors.New("GitLab returned an invalid pipeline status")
		}
		run = next
	}
}

func checkBridges(jobs []bridge) error {
	success := make(map[string]bool)
	for _, job := range jobs {
		if job.Status == "success" {
			success[job.Name] = true
		}
	}
	var missing []string
	for _, service := range []string{"users", "auth", "messages", "files", "stickers", "frontend"} {
		name := "deploy-all:" + service
		if !success[name] {
			missing = append(missing, name)
		}
	}
	if len(missing) > 0 {
		sort.Strings(missing)
		return fmt.Errorf("missing successful downstream jobs: %s; check that the updated CI configuration is committed", strings.Join(missing, ", "))
	}
	return nil
}

func envDefault(key, fallback string) string {
	if s := os.Getenv(key); s != "" {
		return s
	}
	return fallback
}

func seconds(key, fallback string) (time.Duration, error) {
	s := envDefault(key, fallback)
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n <= 0 || n > int64((1<<63-1)/time.Second) {
		return 0, fmt.Errorf("%s must be a positive number of seconds", key)
	}
	return time.Duration(n) * time.Second, nil
}

func loadOptions(args []string) (options, error) {
	cfg := options{
		base:    strings.TrimRight(envDefault("GITLAB_URL", "http://127.0.0.1:8929"), "/"),
		project: envDefault("GITLAB_BUILD_PROJECT", "chickchirick/chickchirick-build"),
		token:   envDefault("GITLAB_TOKEN", os.Getenv("GITLAB_API_TOKEN")),
		ref:     os.Getenv("ref"),
	}
	if len(args) > 1 {
		return cfg, errors.New("usage: gitlab-deploy-all [coordinator-branch]")
	}
	if len(args) == 1 {
		cfg.ref = args[0]
	}
	u, err := url.Parse(cfg.base)
	if err != nil || u.Hostname() == "" || (u.Scheme != "http" && u.Scheme != "https") || u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" {
		return cfg, errors.New("invalid GITLAB_URL")
	}
	if cfg.token == "" {
		return cfg, errors.New("set GITLAB_TOKEN to a user access token with api scope")
	}
	cfg.timeout, err = seconds("GITLAB_DEPLOY_TIMEOUT", "7200")
	if err != nil {
		return cfg, err
	}
	cfg.interval, err = seconds("GITLAB_POLL_INTERVAL", "10")
	return cfg, err
}

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	cfg, err := loadOptions(os.Args[1:])
	if err == nil {
		if strings.HasPrefix(cfg.base, "http://") {
			fmt.Fprintln(os.Stderr, "Warning: GitLab uses HTTP; use only on a trusted network.")
		}
		err = deploy(ctx, cfg, os.Stdout)
	}
	if err != nil {
		if ctx.Err() != nil {
			fmt.Fprintln(os.Stderr, "Waiting interrupted; any started pipeline remains in GitLab.")
			os.Exit(130)
		}
		fmt.Fprintln(os.Stderr, "GitLab deployment error:", err)
		os.Exit(1)
	}
}
