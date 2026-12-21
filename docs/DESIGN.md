# KPORT — Design

macOS menu bar app to see which dev ports are in use and start/stop frontend, backend and Docker services with one click.

## Decisions (grilling session 2026-12-21)

| # | Decision |
|---|----------|
| Q1 | Service registry (name, folder, command, ports) with Start/Stop **plus** scan & kill of unknown ports |
| Q2 | Native SwiftUI `MenuBarExtra` app (no extra port used) |
| Q3 | Per-service log ring buffer (last 500 lines) + "Open in Terminal" |
| Q4 | Default: only current user's processes; "Show all" toggle; system processes hidden & protected |
| Q5 | Stop = SIGTERM whole process tree → wait 3 s → SIGKILL |
| Q6 | Services grouped by project; "Start all / Stop all" per group |
| Q7 | Launch at login (SMAppService); never auto-start services |
| Q8 | Add service: manual form · detect from project folder (package.json, pyproject, Cargo.toml, docker-compose) · adopt a running port |
| Q9 | Config: `~/Library/Application Support/KPORT/services.json`, hot-reloaded on external edit |
| Q10 | Commands run via `/bin/zsh -lc` (login PATH: nvm/pnpm/bun/pyenv); optional per-service `env` |
| Q11 | Port busy on Start → ask "Kill X (pid) and start?" — never kill silently |
| Q12 | Status from `lsof` polling (2 s while menu open, 10 s closed): Running / Starting / Stopped / Crashed |
| Q13 | macOS notification when a managed service dies unexpectedly |
| Q14/19 | Docker: list containers with published ports, start/stop/restart; group by compose project (up/down); registry can hold `compose` services so a group mixes DB-in-Docker with native FE/BE |
| Q20 | Docker daemon down → section greyed "Docker not running" |
| Q21 | Docker via CLI (`docker ps --format json`, `docker compose`) |
| Q15 | No global hotkey in v1 |
| Q16 | SwiftPM, `make app` → unsigned `KPORT.app`, macOS 14+ |
| Q17/18 | Public MIT repo `QuangKhanh1311/kport`, pushed once v1 builds & runs |
| Q22 | Claude: design, contracts, process core. Codex: scanner, detector, docker, config store, UI. Claude reviews + builds |

## Architecture

```
Sources/KPortCore   (library, unit-tested, no UI)
  Models.swift            contracts: ServiceConfig, ListeningPort, DockerContainer, ...
  Shell.swift             run external commands (async)
  ProcessController.swift spawn in own process group, log capture, kill tree   [Claude]
  LogBuffer.swift         ring buffer                                          [Claude]
  PortScanner.swift       lsof parsing, cwd/command lookup, system filter      [Codex]
  ProjectDetector.swift   folder → [ServiceSuggestion]                         [Codex]
  DockerClient.swift      docker/compose CLI wrapper                           [Codex]
  ConfigStore.swift       JSON load/save + file watch                          [Codex]
Sources/KPORT       (SwiftUI app)                                              [Codex]
  KPORTApp.swift, AppModel.swift, Views/*, Notifier.swift, LoginItem.swift
scripts/bundle.sh, Makefile                                                    [Codex]
```

Status rule for a `command` service: Running if any of its ports is LISTEN; Starting if the managed process is alive but no port yet; Crashed if the managed process exited non-zero without a user Stop; else Stopped.
For a `compose` service: Running if any container of the compose project is running.

Safety: never kill pid ≤ 1, processes owned by another user (unless Show all + confirm), processes under `/System`, `/usr/libexec`, `/usr/sbin`, or Docker's own backend (manage via Docker instead).
