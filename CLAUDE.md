# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

MAVT (Mobile App Version Tracker) is a Go 1.27 service (module `github.com/thomas/mavt`, stdlib only) that polls the iTunes Search API for iOS app versions, records version changes as JSON files on disk, and optionally sends Apprise notifications. It runs either as a one-shot CLI or as a daemon that also serves a web UI and REST API.

## Commands

```bash
go build -o mavt ./cmd/mavt        # build
go vet ./... && go fmt ./...       # static checks / formatting
go test ./...                      # there are currently no _test.go files
go test -run TestName ./internal/tracker   # single test, once tests exist

go run ./cmd/mavt -daemon          # daemon + web UI on :8080
go run ./cmd/mavt -add com.apple.Music
go run ./cmd/mavt -check           # check all tracked apps once
go run ./cmd/mavt -list | -updates <bundleID> | -recent 24h | -version
go run ./cmd/mavt -export backup.zip | -import backup.zip
go run ./cmd/mavt                  # no flag: seed apps from MAVT_APPS, then check once

docker build -t mavt:latest .      # build-args GIT_COMMIT / BUILD_DATE feed version ldflags
docker-compose up -d               # needs `docker volume create mavt-data` first; container runs as UID 1000
```

Local runs write to `./data` (gitignored) unless `MAVT_DATA_DIR` is set.

## Architecture

Wiring happens in `cmd/mavt/main.go`: `config.Load()` → `storage.NewStorage` → `notifier.NewNotifier` → `tracker.NewTracker`, then a `switch` on CLI flags picks exactly one command. In `-daemon` mode the HTTP server (`internal/server`) runs in a goroutine while the main goroutine runs an initial check plus a `time.Ticker` loop until SIGINT/SIGTERM.

- **tracker** is the only place business logic lives. `CheckForUpdates` iterates stored apps serially, re-looks each up by bundle ID, and treats *any string inequality* of `Version` as an update (no semver comparison). On change it appends a `VersionUpdate` and overwrites the app record; all updates from one pass are batched into a single notification. Notification errors are logged, never returned. `FirstDiscovered` must be carried over from the stored record whenever an app is re-saved. All user/API-derived strings go through `sanitizeForLog()` before logging.
- **storage** is a JSON-file store under `MAVT_DATA_DIR`: `apps/<bundleID>.json` (single `AppInfo`) and `updates/<bundleID>.json` (append-only `[]VersionUpdate`, rewritten in full on each append). One `sync.RWMutex` guards everything. Which apps are "tracked" is simply which files exist in `apps/` — there is no separate list.
- **appstore** wraps `itunes.apple.com/lookup` and `/search`; every call uses the configured `MAVT_COUNTRY` (default `AU`), so versions/release notes are region-specific.
- **server** registers handlers on a `http.ServeMux` in `server.go`. The entire web UI is a single file, `internal/server/static/index.html`, embedded with `//go:embed` — UI changes require a rebuild. `/api/track` accepts both POST (add) and DELETE (remove app + history). Each handler checks `r.Method` manually.
- **backup** implements ZIP export/import of the data dir, with path-traversal checks and zip-bomb limits (50MB total, 5MB/file, 2000 files).
- **config** reads `MAVT_*` env vars only (no config file); validation requires check interval ≥ 1m and a valid log level. Invalid durations/ints silently fall back to defaults.
- **pkg/models** holds the shared `AppInfo` / `VersionUpdate` structs, which double as the on-disk JSON schema — renaming fields breaks existing data files and backups.

### Gotchas

- `MAVT_APPS` is only applied in the no-flag default mode. `-daemon` and `-check` do **not** seed apps from it; in daemon mode apps are added via the web UI, `POST /api/track`, `-add`, or `-import`.
- `MAVT_ENVIRONMENT=staging` makes the UI footer show a commit badge; it is not listed in `.env.example`.
- The Dockerfile cross-compiles via BuildKit's `TARGETOS`/`TARGETARCH`; keep the builder image's Go version in sync with `go.mod`.

## Environment Variables

`MAVT_APPS`, `MAVT_CHECK_INTERVAL` (default `1h`), `MAVT_COUNTRY` (default `AU`), `MAVT_DATA_DIR` (default `./data`; `/app/data` in Docker), `MAVT_LOG_LEVEL`, `MAVT_SERVER_HOST` (`0.0.0.0`), `MAVT_SERVER_PORT` (`8080`), `MAVT_APPRISE_URL` (enables notifications when set), `MAVT_ENVIRONMENT` (`production`|`staging`). See `.env.example`.

## Releases

- The version string lives in `internal/version/version.go` (`Version` const); `BuildDate`/`GitCommit` are injected via `-ldflags "-X github.com/thomas/mavt/internal/version.GitCommit=..."`.
- The root `VERSION` file and `CHANGELOG.md` (Keep a Changelog format) are maintained by hand and currently lag behind `version.go` — update them together when cutting a release.
- Tag `vX.Y.Z` and push; `.github/workflows/docker-publish.yml` publishes `ghcr.io/hoiber/mavt` (`latest` from `main`, `staging` from `staging`, semver tags from `v*.*.*`).

## Deployment

Work flows `staging` branch → merge into `main`. Both are deployed to Railway, building from source (not from GHCR images):

- Staging: https://mavt-staging.up.railway.app/ (`MAVT_ENVIRONMENT=staging`)
- Production: https://mavt-production.up.railway.app/

`GET /api/health` returns `{"status":"healthy","tracked_apps":N,...}` and is what external monitoring (Gatus) checks, along with `/`, `/api/apps`, and `/api/updates?since=24h`.
