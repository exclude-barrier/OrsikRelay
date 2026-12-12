# Orsik Mobile Bridge – Installation & Operation

As of: 2026-11-04 (Rust bridge). Target path: **fresh, unmodified official Hermes installation**
→ install bridge → provide private HTTPS → create pairing → scan QR/deep link
→ use chat. No Hermes fork, no core patches, no public port.

## 1. Prerequisites

- Official Hermes (Git state, tested here: `NousResearch/hermes-agent`
  `f86276d2`, Python 3.14) runs with an active `api_server` on **loopback**
  (Hermes default `127.0.0.1:8642`, see `API_SERVER_PORT` in `~/.hermes/.env`),
  `API_SERVER_KEY` in a 0600 env.
- A private HTTPS access path to the server (see §4): Tailscale Serve,
  WireGuard+reverse proxy or LAN with a valid certificate.
- `git`, `curl`, `sha256sum` and `tar` on an x86_64 Linux host. The bridge is
  one prebuilt binary; it needs no Python, no `uv` and no compiler.
- **Approval mode `manual`** in the `config.yaml` of the Hermes home behind the
  bridge (`approvals:` / `mode: manual`). With the core default `smart`, a
  helper LLM approves dangerous commands classified as harmless without
  `approval.request`; the device is then not asked (proven live, see
  `bridge-security.md` §4.1).
- Hermes venv with the `messaging` extra (`uv sync --frozen --extra messaging`);
  without it, `aiohttp` is missing and `api_server` does not start.

## 2. Installation

**Quick install / update:** as the user that runs Hermes,
`curl -fsSL https://raw.githubusercontent.com/exclude-barrier/OrsikRelay/main/bridge/install-bridge.sh | bash`
runs every step below (checks, clone of the latest release, `install.sh
--systemd`, `bridge.env`, `install.sh --check`, service start) and prints the
`tailscale serve` command and the pairing command; run again, it updates. The
manual steps:

Get the source of the latest release as the user that runs Hermes, then run
the installer from it (without a path argument it installs the `bridge/`
directory it lives in):

```sh
git clone https://github.com/exclude-barrier/OrsikRelay.git ~/OrsikRelay
cd ~/OrsikRelay && git checkout "$(git describe --tags --abbrev=0)"
bridge/install.sh [--update] [--systemd] [/path/to/bridge/source]
```

- Creates `$BRIDGE_HOME` (default `~/.local/orsik-mobile-bridge`, 0700) and
  installs the **prebuilt binary of the checked-out release tag** as
  `$BRIDGE_HOME/bin/orsik-mobile-bridge`. It downloads
  `orsik-mobile-bridge-x86_64-linux.tar.gz` and its `.sha256` from the GitHub
  release of that tag and aborts before any change when the checksum does not
  match. The new binary must also run on the host before it replaces the old
  one.
- If an installation already exists, `install.sh` aborts without `--update`
  (existing installations/ports are not overwritten). `--update` keeps the
  previous binary as `bin/orsik-mobile-bridge.previous` for `--rollback`.
- `ORSIK_BINARY=/path/to/orsik-mobile-bridge` installs a binary you built
  yourself (`cargo build --release --locked` in `bridge-rs/`) instead of the
  release download; other architectures than x86_64 need this.
- Writes `$BRIDGE_HOME/bridge.env` (0600) as a template.

The release workflow (`.github/workflows/bridge-release.yml`) builds the binary
from the tag with the locked dependencies (`bridge-rs/Cargo.lock`), runs the
unit and installer tests, and attaches the archive, its checksum and a GitHub
build-provenance attestation to the release. To verify provenance before
running the binary, choose a published tag and check out that exact tag:

```sh
TAG=v0.1.0-alpha.22.3  # Choose the published tag to install.
git checkout --detach "refs/tags/$TAG"
ASSET=orsik-mobile-bridge-x86_64-linux.tar.gz
WORK="$(mktemp -d)"
gh release download "$TAG" --repo exclude-barrier/OrsikRelay \
  --pattern "$ASSET" --pattern "$ASSET.sha256" --dir "$WORK" &&
  (cd "$WORK" && sha256sum --strict -c "$ASSET.sha256") &&
  gh attestation verify "$WORK/$ASSET" --repo exclude-barrier/OrsikRelay \
    --source-ref "refs/tags/$TAG" --signer-workflow exclude-barrier/OrsikRelay/.github/workflows/bridge-release.yml &&
  tar -xzf "$WORK/$ASSET" -C "$WORK" --no-same-owner --no-same-permissions orsik-mobile-bridge &&
  ORSIK_BINARY="$WORK/orsik-mobile-bridge" bridge/install.sh --systemd
```

Dependencies change only deliberately (`cargo update -p <crate>` plus a review
of the `Cargo.lock` diff); CI builds with `--locked`.

`bridge.env`:

```
# loopback only; the bridge enforces this
BRIDGE_BIND=127.0.0.1
BRIDGE_PORT=9842
# official api_server; loopback HTTP IP with port only, no hostname,
# no path — otherwise the bridge does not start
BRIDGE_UPSTREAM=http://127.0.0.1:8642
# file with API_SERVER_KEY (0600)
BRIDGE_HERMES_ENV=/home/USER/.hermes/.env
BRIDGE_STATE_DB=/home/USER/.local/orsik-mobile-bridge/state.db
# for deep link/QR
BRIDGE_PUBLIC_BASE_URL=https://<host>
```

`bridge.env` is read like the bridge reads it: `KEY=VALUE` with optional
`export ` and surrounding whitespace, matching outer quotes, and an unquoted
` #` starts an inline comment. If a key appears more than once, the last
occurrence wins.

## 2a. Preflight: `./install.sh --check`

Checks an existing installation **without creating or changing anything**,
reading `$BRIDGE_HOME/bridge.env` line by line as data (`KEY=VALUE`, with
`export`/whitespace/quotes and last-occurrence-wins exactly as the bridge
reads it; comments/blank lines ignored; no `source`, no `eval`). Output per
check exactly one line `OK <name>` / `WARN <name>: <reason>` /
`FAIL <name>: <reason>`; key/token values are never output. Exit code 1
as soon as one check is FAIL, otherwise 0; at the end `PREFLIGHT: PASS` or
`PREFLIGHT: FAIL (<n> failed)`.

```sh
./install.sh --check
```

| Check | Expectation |
|---|---|
| `home_mode` | `$BRIDGE_HOME` exists, mode 700 |
| `env_mode` | `bridge.env` exists, mode 600 |
| `binary` | `$BRIDGE_HOME/bin/orsik-mobile-bridge` executable |
| `bind` | `BRIDGE_BIND` empty or any loopback IP literal (`127.0.0.0/8`, `::1`), like the bridge |
| `upstream` | `BRIDGE_UPSTREAM` (default `http://127.0.0.1:8642`, the Hermes default port) matches `^http://(127.x.x.x\|[::1]):port$` |
| `hermes_env` | `BRIDGE_HERMES_ENV` set, file 0600, with `API_SERVER_KEY=…` |
| `approvals_mode` | `config.yaml` next to the Hermes env file sets `approvals: mode: manual`; if the file is missing or another mode is set there → WARN (core default `smart` sometimes approves without asking) |
| `public_base_url` | empty → WARN (no deep link/QR); otherwise it must start with `https://` |
| `port` | `BRIDGE_PORT` (default 9842): `ss` missing → WARN; listener on loopback/`0.0.0.0` → WARN ("port in use") |
| `hermes_health` | `curl` to `$UPSTREAM/health` == 200; only if `upstream` was OK, otherwise WARN |
| `config` | the installed binary runs its own start-up checks (`orsik-mobile-bridge check-config`): bind, port, upstream, service list, terminal tools, files root, writable store directory |

In addition, the normal installation mode checks **before** any change that the
download tools are present and the checksum matches; otherwise it aborts with
a note. After an installation it reminds you of `./install.sh --check`.

## 2b. Optional: server terminal

The app's **Terminal** opens a server shell for devices with an explicit
`admin grant-terminal DEVICE_ID`. It defaults to off.

For an isolated terminal, install a Bubblewrap build with `--disable-userns`
support and use a private workspace owned by the bridge user:

```sh
install -d -m 700 "$HOME/orsik-terminal"
```

Set these values in `bridge.env` and restart the bridge:

```dotenv
BRIDGE_TERMINAL=1
BRIDGE_TERMINAL_MODE=sandbox
BRIDGE_TERMINAL_WORKSPACE=/home/USER/orsik-terminal
```

- Sandbox mode needs Bubblewrap, util-linux `setsid` and unprivileged user
  namespaces permitted for the bridge service. Startup tests the same
  sandbox configuration. A failed preflight refuses startup.
- Each visit gets a fresh shell with no network, a private process namespace,
  minimal devices, temporary storage and read-only system binaries and libraries.
  The chosen workspace is writable and persists across visits. Keep it
  dedicated to terminal files, including its sockets and hardlinks.
- Existing installations with `BRIDGE_TERMINAL_MODE=host` or no mode use the
  shared tmux session `orsik` and require tmux and util-linux `setsid`.
  That mode grants the shell the bridge user's filesystem and network access.
- The app asks for the phone's screen lock (fingerprint, PIN, pattern) on
  every visit and every return from the background, and never reconnects on
  its own.
- Revoking a device (`admin revoke-device`) ends its open terminal within
  15 s. The audit log names who opened and closed a terminal, never what was
  typed or shown.
- To switch it off again, set `BRIDGE_TERMINAL=0` and restart the bridge; the
  app then shows "switched off".

## 2c. Optional: read-only files and projects

The app's **Files** and **Projects** show one folder of the server, read-only:

```
# in bridge.env, then restart the bridge
BRIDGE_FILES=1
BRIDGE_FILES_ROOT=/home/USER/projects
```

- The root must be an existing absolute folder that contains neither your
  home folder nor the bridge home, `bridge.env`, the state database, the
  Hermes home (`~/.hermes` with the API key) or the Hermes env file, and that
  does not lie inside the bridge or the Hermes home; otherwise the bridge
  does not start and `install.sh --check` says why. `/` and your home folder
  itself are refused. Choose a folder that holds only what the phone may
  read, e.g. `~/projects`.
- Nothing is written. Files up to 8 MiB can be previewed (text, images) or
  saved to the phone; links that point outside the root are shown but not
  opened.
- **Projects** lists the git repositories in the root and one level below
  (`root/repo`, `root/group/repo`) with branch, changed/clean and the last
  commit. git runs with fixed arguments and runs nothing a repository names
  (no `.gitattributes` filters, fsmonitor or hooks); a slow repository is cut
  off after 2 s.
- Every file read is in the audit log (`file_read` with the path).
- Switch it off with `BRIDGE_FILES=0` and a restart.

## 3. Operator Commands (No HTTP Admin)

Pairing codes are generated **exclusively locally** — the file system permissions on
the store are the authorization boundary; devices never get an admin path.

```sh
BRIDGE_ENV_FILE=$BRIDGE_HOME/bridge.env \
  $BRIDGE_HOME/bin/orsik-mobile-bridge admin pairing-code \
  --base-url https://<host>
# -> "Pairing code: XXXX-XXXX-XXXX-XXXX-XXXX-XXXX  (valid 300s, single-use)"
# -> "Deep link:    orsik://pair?server=...&code=..."
# -> ASCII QR (if 'qrencode' is installed)

... admin list-devices
... admin revoke-device <device_id>
```

In the app tap **Scan QR code** and point the camera at the QR in the terminal,
or type the URL and code. The QR appears when `qrencode` is installed on the
machine that runs the command (e.g. `sudo apt install qrencode`).

Security properties: 24 characters, single-use, TTL 300 s, server-bound,
only SHA-256 hash at rest; **no** master key and **no** device key in the link.

## 4. Private HTTPS (One Path Is Enough)

- **Tailscale Serve** (in the tailnet, no funnel):
  `tailscale serve --bg --https=8443 http://127.0.0.1:9842`
  → `https://<host>.<tailnet>:8443`
- **WireGuard + reverse proxy**: Hermes/bridge remain on loopback; the proxy
  terminates a publicly trusted certificate and forwards only the
  source allowlist.
- **LAN**: valid certificate via split DNS to the private address.

No plaintext HTTP, no TLS bypass, no public port. The Android app
checks certificate + contract; it aborts on an invalid certificate.

## 5. Start / Stop / Status

Without systemd:

```sh
BRIDGE_ENV_FILE=$BRIDGE_HOME/bridge.env $BRIDGE_HOME/bin/orsik-mobile-bridge
```

With `--systemd` (user unit `orsik-mobile-bridge.service`):

```sh
systemctl --user enable --now orsik-mobile-bridge.service
systemctl --user status  orsik-mobile-bridge.service
systemctl --user restart orsik-mobile-bridge.service
```

## 5a. Interactive local settings

Run `omb setup` as the user who owns the running bridge. For an installation
owned by `hermes-agent`, a different administrator can open it with
`sudo -u hermes-agent -H /home/hermes-agent/.local/bin/omb setup`.

The full-screen terminal interface uses arrow keys and Enter. Esc returns or
cancels, Ctrl+S opens the save confirmation, and Ctrl+Q exits with a discard confirmation
when needed. Confirmation dialogs start on Cancel. Terminal/file switches and
the shared folder remain a draft until saved; individually confirmed device
permissions apply immediately. Global settings require a manual service
restart, available through **Restart bridge** with a separate confirmation.

Use `--language de` or `--language en`, or change the language in the menu.
German uses proper Unicode umlauts. English is the default. Save a language
change in setup to persist `OMB_LANGUAGE=de|en` for both setup and update; a
language-only change takes effect without a service restart. No key material is displayed or edited. The
menu is part of the bridge binary (`omb` is a link to it).

## 6. Update / Rollback / Backup / Restore / Uninstall

With the local administration CLI installed, run `omb update` and confirm
the prompt. It first checks the latest tagged release; an already installed
commit is reported without reinstalling or restarting. A failed check does not
start an installation. It uses the bootstrap installer built into the binary
and a fresh temporary
checkout of the official release; your working checkout remains untouched.
The installer backs up the store and preserves `bridge.env` and device grants.
Use `omb update --no-service` to skip systemd changes, or `--yes` for an
explicitly authorized unattended run. Failed updates are not retried.
The bootstrap layout (`BRIDGE_HOME/bridge.env`, Hermes `HERMES_HOME/.env`)
is required; externally located env files need the manual procedure below.
The CLI becomes available after an initial update through the regular installer.

- **Update:** back up the store (see below), switch the checkout to the new
  release and replace the binary; `bridge.env` and the store are retained,
  pairing/tokens survive:

  ```sh
  cd ~/OrsikRelay && git fetch --tags
  git checkout "$(git describe --tags --abbrev=0 origin/main)"
  bridge/install.sh --update --systemd
  systemctl --user restart orsik-mobile-bridge.service
  bridge/install.sh --check
  ```

- **Rollback:** `bridge/install.sh --rollback` puts the previous binary back
  and restarts the unit; the replaced binary becomes the new `.previous`. The
  store is not touched. A store that a newer bridge already migrated needs its
  pre-migration backup as well (see below).
- **From the Python bridge (up to alpha.19):** `omb update` of the Python
  bridge installs a binary release like any other update: it backs up the
  store with the old bridge, installs the binary, points the unit and the
  `omb` link at it and keeps the old `venv/` untouched. The store and every
  paired device stay valid (same file, same schema). Once the binary runs,
  remove the old environment with `rm -rf $BRIDGE_HOME/venv`. To go back
  before that, run `install.sh` of the old release with `--update`.
- **Uninstall:** `./install.sh --uninstall` (stop/remove the unit) and
  `rm -rf $BRIDGE_HOME` (binary + store). Hermes and its models remain untouched.

### Backup / Restore

Operator backup of the store (atomic via a temp file + hardlink, target
0600; an already existing target is never overwritten):

```sh
BRIDGE_ENV_FILE=$BRIDGE_HOME/bridge.env \
  $BRIDGE_HOME/bin/orsik-mobile-bridge admin backup $BRIDGE_HOME/state.db.bak
# -> "backup written: /home/USER/.local/orsik-mobile-bridge/state.db.bak"
# -> on error: "error: ..." on stderr, exit 1
```

- **Pre-migration backup (automatic):** If the bridge opens a store with an
  older schema (1 ≤ `user_version` < current version), it creates
  `state.db.pre-v<version>.bak` **before** the migration (0600, likewise atomic).
  A fresh DB (`user_version` 0) gets no backup. An already existing
  target is not overwritten but stored as
  `state.db.pre-v<version>.<timestamp>.bak`. If the backup fails,
  the bridge does **not** open the store and migrates nothing.
- **Restore:** prepare a fresh database from the backup. The command keeps the
  bridge's server identity when present and resets device keys, terminal grants
  and pairing codes. It writes a new 0600 file and refuses to replace an
  existing destination.

  ```sh
  "$BRIDGE_HOME/bin/orsik-mobile-bridge" admin prepare-restore \
    "$BRIDGE_HOME/state.db.bak" "$BRIDGE_HOME/state.restored.db"
  ```

  Stop the bridge, point `BRIDGE_STATE_DB` at the new file, then start the bridge.
  Pair each authorized device again and re-grant terminal access only where
  needed. Using a new filename keeps the former database and its SQLite
  sidecars together for inspection.

- **Rollback after a schema migration:** use a fresh database for the older
  binary and pair again when it cannot read the prepared store. A raw file
  rollback to a pre-migration backup also rolls back authorization. Keep such
  a database offline until all historic keys, codes and terminal grants have
  been removed.

## 7. Verified Path (build-host, 2026-10-10)

Fresh official core (`f86276d2`) → bridge installed (source checkout,
`uv` venv) → loopback proxy → Tailscale Serve `:8443` → emulator API 36 →
live acceptance **37/37 green** (`bridge/tests/acceptance_live.py`). Details:
`docs/bridge-e2e.md`.
