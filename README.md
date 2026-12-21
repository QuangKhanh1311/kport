# KPORT

KPORT is a native macOS menu bar app for the ports and services in your development projects. Keep frontend, backend and Docker Compose services in one registry, start or stop a whole project, inspect captured logs, and find the process occupying a port without leaving your menu bar. It uses no local web server and stays out of the Dock.

## Features

- Group services by project, with individual and group start/stop controls.
- See TCP listeners, their processes and working folders; adopt a running port into the registry.
- Detect service suggestions from project folders or add commands manually.
- Manage Docker containers and Compose projects through the Docker CLI.
- View the last 500 log lines per managed command, copy output and open its folder in Terminal.
- Open localhost URLs, receive crash notifications and optionally launch KPORT at login.
- Edit a JSON registry that reloads automatically when changed externally.

## Requirements

- macOS 14 or later. The supplied Makefile currently targets Apple Silicon (`arm64`); for Intel, pass `TARGET=x86_64-apple-macos14.0` to `make`.
- Xcode Command Line Tools (`xcode-select --install`).
- Docker CLI and a running Docker daemon for Docker features; other features work without Docker.

## Can't see the menu bar icon?

On MacBooks with a notch, a crowded menu bar hides new icons behind the camera housing. Open KPORT again (Spotlight, Finder or `open -a KPORT`) and the same panel appears as a regular window. ⌘-drag menu bar icons to reorder them, or hide some in System Settings → Menu Bar.

## Build and install

```sh
make app       # Compile build/KPORT (raw executable)
make bundle    # Create and ad-hoc sign build/KPORT.app
make install   # Build and copy to /Applications/KPORT.app (replaces that app)
make test      # Compile and run the core test harness
open /Applications/KPORT.app
```

For a raw executable run, use `./build/KPORT`; it still runs as a menu bar agent. Notifications and launch at login require the app bundle. Enable login launch after installing the app at its intended location. KPORT never starts your registry services automatically at login.

The Makefile calls `swiftc` directly and applies a virtual filesystem overlay for stale module maps in broken Command Line Tools installs. Use these make targets on affected machines. `Package.swift` is also provided for `swift build` on healthy toolchains. The app uses Swift 5 language mode, Foundation and native Apple frameworks, without third-party packages.

## Configuration

The registry lives at `~/Library/Application Support/KPORT/services.json`. Open **Settings** from the menu bar to add or edit services, detect them from a folder, or reveal the config in Finder. Names and existing folders are required; ports must be between 1 and 65535. Folder paths may start with `~`.

```json
{
  "version": 1,
  "services": [
    {
      "id": "9A0E7D44-2222-4444-8888-000000000001",
      "name": "Vite frontend",
      "group": "My project",
      "kind": "command",
      "directory": "~/Projects/my-project/frontend",
      "command": "npm run dev -- --port 5173",
      "ports": [5173],
      "env": { "NODE_ENV": "development" }
    },
    {
      "id": "9A0E7D44-2222-4444-8888-000000000002",
      "name": "FastAPI backend",
      "group": "My project",
      "kind": "command",
      "directory": "~/Projects/my-project/backend",
      "command": "uv run uvicorn app.main:app --reload --port 8000",
      "ports": [8000],
      "env": { "APP_ENV": "development" }
    },
    {
      "id": "9A0E7D44-2222-4444-8888-000000000003",
      "name": "Compose database",
      "group": "My project",
      "kind": "compose",
      "directory": "~/Projects/my-project",
      "command": "-f compose.dev.yml",
      "ports": [5432],
      "env": {}
    }
  ]
}
```

Commands run through `/bin/zsh -lc` in the configured folder, with per-service environment overrides. For Compose entries, `command` contains optional extra arguments before `up -d` or `down`. Compose environment configuration belongs in the project's `.env` file; per-service `env` overrides currently apply to command services only. Give each service a stable, unique UUID. Treat the registry as trusted code: starting a service executes its configured command.

## Safety

- Stopping a process sends **SIGTERM**, waits up to **3 seconds**, then sends **SIGKILL** to surviving processes in the tree. Managed commands run in their own process group.
- System processes and Docker's port forwarders are protected. Manage Docker services with container or Compose controls.
- The Other ports **Kill** action always asks for confirmation. Starting a service on an occupied port also asks before killing the conflicting listener. Registry **Stop** is an explicit stop action and can stop an existing listener on the service's declared ports.
- Other ports shows your processes by default; **Show all (incl. system)** reveals additional listeners, while protected processes keep their Kill button disabled.
- Quitting stops commands KPORT started. Detached Docker containers and Compose projects retain their Docker lifecycle until you stop them explicitly.
- Logs and environment values can contain secrets; the local JSON config is plain text.

## Roadmap

- Global hotkey to open KPORT.

## License

[MIT](LICENSE).

## Tiếng Việt

KPORT là ứng dụng trên thanh menu macOS để quản lý cổng và dịch vụ khi lập trình.  
Gom frontend, backend và Docker Compose theo dự án, rồi bật/tắt từng dịch vụ hoặc cả nhóm.  
Xem tiến trình đang giữ cổng, nhận diện dịch vụ từ thư mục, nhận thông báo lỗi và đọc log.  
Yêu cầu macOS 14+ và Xcode Command Line Tools; Docker là tùy chọn.  
Dùng `make app`, `make bundle`, `make install` để biên dịch/cài đặt và `make test` để kiểm thử.  
Cấu hình JSON nằm tại `~/Library/Application Support/KPORT/services.json`, có thể sửa trong Settings.  
Thao tác Kill luôn cần xác nhận; khi dừng sẽ gửi SIGTERM, chờ 3 giây rồi SIGKILL nếu cần.  
Giấy phép MIT; phím tắt toàn cục nằm trong kế hoạch phát triển.
