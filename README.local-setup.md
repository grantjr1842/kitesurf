# Kitesurf — local setup on this machine

Kitesurf is Cloudflare's experimental browser engine that runs entirely on Cloudflare Workers
(workerd). It parses HTML, applies CSS, executes page JavaScript, renders screenshots, and speaks
the Chrome DevTools Protocol, so Puppeteer / Playwright / Chrome DevTools can drive it.

Everything runs inside **WSL2 (Ubuntu-26.04)**, per the standing "always use WSL2 for project
execution" preference. Both engines are reachable from Windows on `127.0.0.1` through WSL2 localhost
forwarding (verified).

The whole toolchain is managed by **mise**: the project pins every tool in `mise.toml` and exposes
every workflow as a `mise run` task, so there are no hand-made symlinks or PATH hacks.

## Two ways to run it — both are running now

| | Image (`ghcr.io/cloudflare/kitesurf`) | Built from source |
|---|---|---|
| Endpoint | `http://127.0.0.1:8799` | `http://127.0.0.1:8800` |
| CDP | `ws://127.0.0.1:8799/devtools/browser` | `ws://127.0.0.1:8800/devtools/browser` |
| Needs | Docker only | Bazel + Rust toolchain + Node |
| Start time | seconds | the first Bazel build compiles the Rust core to wasm (~1 h 20 m on this box, then cached) |
| Use it for | CI, quick local runs, agent CDP clients | hacking on the engine itself |

## The project toolchain (mise)

`/home/gfunk/projects/kitesurf/mise.toml` pins everything and defines the tasks:

| Tool | Version | Why |
|---|---|---|
| node | 26.15.0 | the repo needs Node 22+ (CONTRIBUTING.md); this is the current LTS |
| pnpm | 9.15.4 | the version `package.json` pins in `packageManager` |
| bazel | 9.3.0 | the version in `.bazelversion` — keep the two in sync, they describe the same build |
| rust | nightly-2026-05-14 | the channel in `rust-toolchain.toml`, with wasm32-unknown-unknown |
| aube | 2.11.3 | pnpm-compatible package manager (see the note below) |
| pixi | 0.86.0 | conda side of the toolchain |

```bash
cd /home/gfunk/projects/kitesurf
mise trust          # once, after a fresh clone: mise refuses untrusted project configs
mise install        # install the pinned toolchain
mise run <task>
```

### Tasks

| Task | What it does |
|---|---|
| `mise run deps` | `pnpm install --frozen-lockfile` |
| `mise run deps:aube` | the same with aube instead of pnpm (see the note below) |
| `mise run build` | Bazel: the wasm modules and worker bundles |
| `mise run dev` | build, then serve the engine with `wrangler dev` on `$KITESURF_PORT` |
| `mise run check` | `bazel test //:check` plus the tracked-file checks |
| `mise run test` | the unit tests |
| `mise run test:e2e` | the e2e tests |
| `mise run fmt` / `mise run lint` | format / lint |
| `mise run smoke` | CDP smoke test against a running engine (targets `KITESURF_PORT`, i.e. 8800; `PORT=8799` tests the container) |
| `mise run engine:docker` | start the engine container with Docker on 8799, using the local patched image when present |
| `mise run engine:wslc` | start the same engine with the WSL container CLI (`wslc`) on 8798 |
| `mise run engine:docker:stop` / `:status` | stop it / show its health; the `engine:wslc:stop` / `:status` pair does the same on 8798 |

The one-off scripts in `/home/gfunk/projects/kitesurf-setup/` are thin wrappers over those tasks.

## aube: installed, but pnpm stays the installer

`aube` (a Rust Node package manager) reads this repo's `pnpm-lock.yaml` and resolves the workspace
correctly — `aube ci --frozen-lockfile` finished in 12 s against the committed lockfile. But it does
**not run dependency postinstall scripts**, so `esbuild`, `sharp` and `workerd` never get their
binary installed (`node_modules/.bin` had no `esbuild`, `wrangler` or `workerd`), and `aube check`
reported a broken link. The repo needs those postinstall scripts, so **pnpm stays the installer**
and aube is available for experiments through `mise run deps:aube`. That task is **destructive**:
`aube ci` deletes `node_modules` and never runs the postinstall scripts, so the tree is left without
esbuild, sharp and workerd. `mise run deps` restores a working install.

pixi is installed for the conda side of the toolchain. This repo has no Python dependencies, so
pixi is there for anything added later rather than replacing mise.

## Managers, updated

| Where | What | Result |
|---|---|---|
| WSL | mise | 2026.12.7 (self-updated, and the apt copy upgraded so both match) |
| WSL | node / npm / pnpm / aube / pixi / uv / bazelisk / cargo-binstall | all on their newest releases |
| WSL | uv | 0.13.15 |
| WSL | pixi | 0.86.0 |
| Windows | mise | 2026.12.7 — the standalone build at `%USERPROFILE%\.local\bin\mise.exe`; winget only ships 2026.12.6 and mise cannot self-update a winget install, so the standalone copy is the one on PATH |
| Windows | node / npm / pnpm / aube / pixi / uv / bazelisk / cargo-binstall | pinned in `%USERPROFILE%\.config\mise\config.toml` and installed; a freshly launched shell resolves them from `%LOCALAPPDATA%\mise\shims` (node v26.15.0, pnpm 12.29.0, aube 2.11.3, pixi 0.86.0, uv 0.13.15) |
| Windows | PATH | `%LOCALAPPDATA%\mise\shims` was moved to the front of the **user** PATH and is also the first entry in the machine PATH, so a newly launched shell takes every mise-managed tool from it — including **node v26.15.0**, which now beats the system install (`C:\Program Files\nodejs`, node 26.12.1 / npm 11.20.0). The previous user PATH is saved in `artifacts/windows-user-path.backup.txt` |

On Windows `bazel` is a copy of `bazelisk.exe` placed in `C:\Users\gfunk\.local\bin` (Bazelisk
installs under its own name, but the repo calls `bazel`). It is not a mise shim, so it does not follow
the mise pins; inside the project the mise-managed `bazel 9.3.0` is what `mise exec` gives you.

## DevTools frontend: the ruleIds guard

`http://127.0.0.1:8799/inspector` is the Chrome DevTools frontend served by the engine. Its SDK
assumes `Network.emulateNetworkConditionsByRule` returns a `ruleIds` array and reads the length of
that array without a guard. Kitesurf answers a CDP method it knows but does not implement with an
empty result (`Overlay.enable`, `Cast.enable` and `Memory.getDOMCounters` all answer `{}`), so the
assumption is not safe against this engine, and the Network panel threw `TypeError: Cannot read
properties of undefined (reading 'length')` twice on boot. Fixed in two places:

| Where | Change |
|---|---|
| repo (`MODULE.bazel`) | `patch_cmds` on `devtools_frontend` rewrites `c<d.ruleIds.length` to `c<(d.ruleIds||[]).length` when the bundle is fetched; a grep pair fails the build if a re-pin moves that read |
| local image (`kitesurf-setup/image/Dockerfile`) | the same edit applied to `ghcr.io/cloudflare/kitesurf:latest`, tagged `kitesurf-engine:devtools-ruleids`, which is what `kitesurf-start.sh` starts |

`mise run engine:docker` starts the locally built `kitesurf-engine:devtools-ruleids` when that
tag exists and falls back to the upstream image otherwise, so the container it starts carries the
guard here. `KITESURF_IMAGE` overrides the choice, and `bash tools/local/engine-container.sh image`
prints the image it resolved.

Verified on 8799: 0 console errors, and the Elements/Styles panels plus the example.com render are
unchanged. `/inspector/core/sdk/sdk.js` is served with `max-age=3600`, so a browser that already
loaded the old copy keeps it until the cache expires — a different origin (`http://localhost:8799`)
or a hard reload shows the fixed bundle immediately.

## Container runtimes

Both container tasks drive `tools/local/engine-container.sh`, which selects the backend from
`KITESURF_RUNTIME`:

| Task | Runtime | Port | Container |
|---|---|---|---|
| `mise run engine:docker` | Docker | 8799 | `kitesurf` |
| `mise run engine:wslc` | WSL container CLI (`wslc`) | 8798 | `kitesurf-wslc` |

`wslc` is the WSL 3.x container CLI (`wslc.exe`, callable from inside the distro through interop).
It runs the same image, and the script absorbs three differences:

- it accepts only the `no` and `always` restart policies, so it gets `--restart always` where Docker
  gets `unless-stopped`
- it has no `--add-host`, so the `host.docker.internal` mapping stays Docker-only
- it keeps a separate image store, so the first `engine:wslc` run imports
  `kitesurf-engine:devtools-ruleids` from the local Docker copy (`docker save` then `wslc load`)
  rather than pulling an unpatched image from a registry

Both bind to 127.0.0.1 only. `KITESURF_CONTAINER_PORT` and `KITESURF_CONTAINER_NAME` override the
port and the name, and `bash tools/local/engine-container.sh image` prints the image the chosen
runtime resolved.

Verified with `wslc` 3.0.5 on this host: `/health` answers `kitesurf: OK` on 8798, `sdk.js` carries
the `ruleIds` guard, and `PORT=8798 mise run smoke` completes 3/3 (Example Domain, Hacker News,
TodoMVC: React).

## Ports

| Port | Purpose |
|---|---|
| **8799** | Kitesurf engine from the prebuilt image, run by Docker |
| **8798** | Kitesurf engine from the same prebuilt image, run by the WSL container CLI |
| **8800** | Kitesurf engine built from source |
| 8787 | **Already occupied** on this host by the unrelated `eventbridge-rs-gateway` container — do not touch it |
| 9229 | Chrome DevTools inspector port (source-build run) |
| 3210 | Kitesurf example todo app used by the e2e suites (3000 is taken by `relayd`) |

## Daily use

```bash
# in WSL2
/home/gfunk/projects/kitesurf-setup/kitesurf-start.sh   # start the prebuilt engine (idempotent)
/home/gfunk/projects/kitesurf-setup/kitesurf-stop.sh    # stop it
/home/gfunk/projects/kitesurf-setup/kitesurf-dev.sh     # (re)start the locally built engine on 8800
/home/gfunk/projects/kitesurf-setup/kitesurf-smoke.sh   # CDP smoke test + screenshots
```

From Windows there is a helper script in this workspace:

```powershell
.\kitesurf.ps1 status     # engine health + CDP endpoint
.\kitesurf.ps1 start      # start the container
.\kitesurf.ps1 stop       # stop the container
.\kitesurf.ps1 dev        # (re)start the source-built engine
.\kitesurf.ps1 smoke      # CDP smoke test
.\kitesurf.ps1 devtools   # open the DevTools UI in the default browser
```

Then from any CDP client:

- Landing page / DevTools UI: <http://127.0.0.1:8799/>
- Engine health: <http://127.0.0.1:8799/health> -> `kitesurf: OK` (and `:8800/health` for the source build)
- CDP discovery: <http://127.0.0.1:8799/json/version>, <http://127.0.0.1:8799/json/list>
- Open a page straight into DevTools: <http://127.0.0.1:8799/?url=https://example.com>

```js
// puppeteer-core
import puppeteer from "puppeteer-core";
const browser = await puppeteer.connect({ browserWSEndpoint: "ws://127.0.0.1:8799/devtools/browser" });
const page = await browser.newPage();
await page.goto("https://example.com/");
await page.screenshot({ path: "page.png" });
await browser.disconnect();
```

## Verification performed

1. **Engine health** — `GET /health` -> `200 kitesurf: OK` on **both** 8799 and 8800;
   `GET /json/version` -> `{"Browser":"Kitesurf/0.0.1","Protocol-Version":"1.3",...}`.
2. **Chrome DevTools UI** — opened `http://127.0.0.1:8799/?url=https://example.com` in a real browser:
   the bundled frontend connected to the engine over CDP and rendered example.com inside the
   DevTools viewport.
3. **Cloudflare's own Playwright suite** (`docker/examples/playwright`, unmodified) against the
   container: **3 passed** — lists the todos from the API / adds a todo / takes a screenshot.
4. **Cloudflare's own Puppeteer suite** (`docker/examples/puppeteer`, unmodified): **3 passed** —
   lists the todos from the API / adds a todo / saves a screenshot **and a PDF**.
5. **CDP smoke run** through `mise run smoke` against **both** engines (8799 and 8800):
   `https://example.com/` (200, "Example Domain"), `https://news.ycombinator.com/` (200, "Hacker News"),
   `https://todomvc.com/examples/react/dist/` (200, "TodoMVC: React" — the React app really rendered).
6. **Tool resolution** — inside the repo an interactive shell resolves `bazel 9.3.0`, `pnpm 9.15.4`,
   `node v26.15.0` and `aube 2.11.3` through mise alone; `mise run deps`, `mise run build`,
   `mise run dev`, `mise run smoke` and `mise run engine:docker:status` all complete.
7. **Windows-side reachability** — `curl.exe http://127.0.0.1:8799/health` from PowerShell -> `200`.
8. **Footprint** — engine idles at ~394 MiB RSS, matching upstream's documented ~350 MiB.
9. **The repo's own gate** — `mise run check` runs `bazel test //:check` plus the tracked-file
   checks: 32 targets, 30 passed on the first run and the two failures above were the kache path.
   After restoring kache 2.3.0 both `//:cargo_lock_test` and `//scripts:helpers_test` pass.

## Toolchain notes (things that bit on this host)

- **mise trust** — mise refuses project config files it has not seen before. After a fresh clone,
  run `mise trust` in the project once.
- **pnpm version conflicts** — the global mise config has `pnpm = "latest"` (12.29.0) while this repo
  needs 9.15.4, and the repo's own scripts spawn a nested `pnpm --filter ...` that resolves `pnpm`
  from `PATH`. The project therefore pins the plain `pnpm` key (not `npm:pnpm`), which overrides the
  global one for this project and makes the nested call use 9.15.4 too.
- **A background service dies with its shell** — start long-running engines with `setsid nohup ... &`;
  `kitesurf-dev.sh` clears any stale holder of port 8800 first (`ss -lnt sport = :8800`), so a
  stopped or killed instance never blocks the next start.
- **Port handover** — a stopped `wrangler dev` can hold 8800 for a moment; the new instance then
  fails with "Address already in use". Check the port before starting a replacement.
- **kache must stay installed at 2.3.0** — `~/.cargo/config.toml` points the rustc wrapper at
  `/home/gfunk/.local/share/mise/installs/cargo-kache/2.3.0/bin/kache` by absolute path, while the
  global mise config pins `cargo:kache` to 2.5.1. When the manager was upgraded, mise pruned 2.3.0
  and the dangling path broke every cargo call: `//:cargo_lock_test` failed with
  "could not execute process .../cargo-kache/2.3.0/bin/kache" and `//scripts:helpers_test` timed
  out. `mise install cargo:kache@2.3.0` restores the path; keep both versions installed, or repoint
  the Cargo config at the version mise actually pins.

## Security

Cloudflare's own warning applies here: the engine runs page JavaScript inside `workerd`, which is
**not a hardened sandbox**, and the engine has **no authentication**. Do not open untrusted sites with
it, and do not publish ports 8799/8800 on a public network. Both are bound to `127.0.0.1` only.

Cloudflare's Dynamic Workers (Workers **Paid** plan) are only needed to run Kitesurf *on Cloudflare*.
The local image needs no Cloudflare account.
