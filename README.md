# n8n for cPanel — `n8nctl`

Install and run [n8n](https://n8n.io) on **cPanel and other shared Linux hosting** with one command. No root, no Docker, no WHM.

```bash
curl -fsSL https://github.com/ShiponKarmakar/n8n-cpanel/releases/latest/download/install.sh | bash
```

Run it in **cPanel → Advanced → Terminal**, or over SSH as your cPanel user. It asks for a web address (press Enter for recommended settings, or choose Custom), then:

1. creates the subdomain in cPanel,
2. downloads a prebuilt, checksum-verified n8n,
3. points the domain at it over HTTPS,
4. starts it and adds a watchdog.

You get a working `https://n8n.yourdomain.com/` in about 3 minutes.

---

## Features

| | |
|---|---|
| **One-line install** | Interactive wizard, or fully scripted with flags (`--domain … -y`). |
| **No server-side `npm install`** | Downloads a prebuilt bundle built on AlmaLinux 8 (glibc 2.28), so it runs on every EL8+ / CloudLinux 8+ server. Falls back to npm when no bundle exists for that version; npm needs about 1 GB of memory, so small hosting plans should use a bundle. |
| **Uses the host's Node.js** | Finds CloudLinux `alt-nodejs`, EasyApache `ea-nodejs`, nvm or system Node. If none fits, it downloads the official Node.js build and checks its checksum. |
| **Watchdog** | One cron entry restarts n8n if it crashes or stops answering, and after a reboot. If n8n crashes 5 times in 15 minutes, the watchdog stops retrying instead of restarting forever. |
| **Safe updates** | `n8nctl update` backs up first, switches versions instantly, waits for n8n to answer, and **rolls back automatically** (data included) if the new version fails. `n8nctl rollback` goes back manually. |
| **Backups** | Daily or weekly scheduled backups taken while n8n keeps running (SQLite snapshot or `pg_dump`). Old ones are deleted automatically. `restore` takes a safety backup first and restores the matching encryption key. |
| **Multiple instances** | Several n8n sites in one account (`-i staging`), each with its own domain, port, data and backups. Downloaded n8n versions are shared between them. |
| **Full configuration** | `n8nctl config set memory=1024 profile=strict N8N_SMTP_HOST=…`. Settings are checked before they're saved and n8n restarts to apply them. Generated settings and your own settings are kept in separate files, so your changes survive updates. |
| **Security profiles** | `strict` / `standard` / `open` control what the Code node may load and whether it can read environment variables. |
| **Diagnostics** | `n8nctl doctor` checks glibc, Node.js, disk and inode quota, memory limits and internet access. It also proves whether your host lets `.htaccess` proxy requests, by running a real request through Apache. |
| **Leaves your files alone** | Writes only a marked block in `.htaccess`, keeps your other rules, and keeps a copy of the original. Everything else lives in `~/n8n-stack`. |
| **Database choice** | SQLite (default). Or PostgreSQL: either created for you through cPanel, or an external server. |
| **Automation-friendly** | `--json` output for `status`, `list` and `config`; non-interactive `-y`; clear exit codes. |

## Requirements

- **Linux x86_64** with **glibc 2.28+** (AlmaLinux / Rocky / CloudLinux 8 or 9, Ubuntu 20.04+). arm64 works with `--method npm`.
- Terminal or SSH access for your cPanel user.
- Apache that lets `.htaccess` proxy requests (`[P]` rules with mod_proxy). Most cPanel hosts allow this; `n8nctl doctor --domain …` tests it.
- About **2.5 GB disk**, **150k inodes** (files) and **1 GB RAM** (n8n uses 400–700 MB).

CentOS 7 / CloudLinux 7 (glibc 2.17) **cannot** run current n8n.

## Install

```bash
# check the account first (optional but recommended)
curl -fsSL https://github.com/ShiponKarmakar/n8n-cpanel/releases/latest/download/n8nctl | bash -s -- doctor --domain n8n.example.com

# install with questions
curl -fsSL https://github.com/ShiponKarmakar/n8n-cpanel/releases/latest/download/install.sh | bash

# or fully scripted
curl -fsSL https://github.com/ShiponKarmakar/n8n-cpanel/releases/latest/download/install.sh | bash -s -- \
  --domain n8n.example.com --db sqlite --memory 768 --timezone Europe/Berlin --backup daily -y
```

Then open `https://n8n.example.com/` and create the owner account. Open a new terminal (or run `source ~/.bashrc`) for the `n8nctl` command.

<details>
<summary>All install options</summary>

```
Where
  -d, --domain NAME        domain or subdomain for n8n (subdomains are created automatically)
  -i, --instance NAME      install another n8n next to the first (default: "default")
      --docroot DIR        document root, when not on cPanel
      --proxy MODE         htaccess (default), apache (root include, websockets) or none
      --port N             local port (default: chosen automatically)
What
      --version X.Y.Z      n8n version (default: newest stable)
      --channel C          stable (default) or beta
      --method M           auto (default), bundle (prebuilt download) or npm (build on the server)
      --node PATH          use this Node.js binary instead of auto-detecting
Database
      --db sqlite|postgres sqlite (default) or postgres (created via cPanel when no --db-host)
      --db-host H --db-port P --db-name N --db-user U --db-pass S   external PostgreSQL
Tuning
      --memory MB          Node.js heap for n8n (default 512)
      --concurrency N      parallel production executions (default 5)
      --timezone TZ        e.g. Europe/Berlin (default: server timezone)
      --profile P          Code node security: strict | standard (default) | open
      --prune-hours H      keep execution history this long (default 168 = 7 days)
      --backup S           daily (default), weekly or off
      --backup-keep N      backups to keep (default 7)
Other
      --no-start  --no-cron  -y/--yes
```
</details>

## Everyday use

```bash
n8nctl status                 # state, health, memory, version, backups   (--json, --deep)
n8nctl logs -f                # follow n8n's log                          (--watchdog for n8nctl's own)
n8nctl restart
n8nctl update                 # newest stable, with backup + auto-rollback
n8nctl update 1.2.3           # a specific version (or: beta)
n8nctl rollback               # back to the previous version
n8nctl backup                 # backup now                                (-o ~/somewhere, --no-binary)
n8nctl backup list
n8nctl restore <file>
n8nctl doctor                 # health check with hints
```

### Configuration

```bash
n8nctl config list
n8nctl config set memory=1024 concurrency=3
n8nctl config set domain=flows.example.com         # moves n8n to a new (sub)domain
n8nctl config set profile=strict
n8nctl config set backup-schedule=weekly backup-keep=4
n8nctl config set port=auto                        # pick a new local port

# any n8n environment variable (stored in custom.env)
n8nctl config set N8N_EMAIL_MODE=smtp N8N_SMTP_HOST=mail.example.com N8N_SMTP_PORT=465 \
  N8N_SMTP_SSL=true N8N_SMTP_USER=n8n@example.com N8N_SMTP_PASS='secret' \
  N8N_SMTP_SENDER='n8n <n8n@example.com>'
n8nctl config unset N8N_LOG_LEVEL
n8nctl config edit                                 # open custom.env in $EDITOR
```

| Setting | Default | Meaning |
|---|---|---|
| `domain` | — | Public hostname |
| `memory` | 512 | Node.js heap (MB) for n8n; task runners get half |
| `concurrency` | 5 | Parallel production executions |
| `timezone` | server | Timezone for schedules |
| `profile` | standard | Code node sandbox (see below) |
| `prune-hours` | 168 | Delete execution history older than this |
| `backup-schedule` / `backup-keep` / `backup-binary` | daily / 7 / yes | Automatic backups |
| `autostart` / `health-restart` | yes / yes | Watchdog behaviour |
| `log-max-mb` / `log-keep` | 20 / 5 | Log rotation |
| `proxy` | htaccess | `htaccess`, `apache` or `none` |
| `channel` / `method` / `node` | stable / auto / auto | Update source |

**Security profiles**

| Profile | Code node built-in modules | External npm modules | Env access | Execute Command node |
|---|---|---|---|---|
| `strict` | `crypto` | no | blocked | n8n default (disabled) |
| `standard` | crypto, url, util, path, querystring, buffer, zlib, stream, events | no | blocked | n8n default (disabled) |
| `open` | all | all installed | allowed | **enabled** — workflows can run shell commands as your user |

### More instances

```bash
n8nctl -i staging install --domain staging-n8n.example.com
n8nctl list
n8nctl -i staging update beta
```

### Other tools

```bash
n8nctl export ~/n8n-export        # workflows + (encrypted) credentials as JSON
n8nctl import ~/n8n-export
n8nctl n8n --help                 # run the n8n CLI with this instance's settings
n8nctl reset-owner                # forgot the owner password and email isn't set up
n8nctl versions                   # what is available / installed
n8nctl releases prune             # delete n8n versions no instance uses
n8nctl self-update
n8nctl uninstall                  # keeps data in ~/n8n-stack/removed/   (--purge deletes)
```

## How it works

```
Browser ──https──▶ Apache (cPanel, AutoSSL)
                     │  .htaccess block:  RewriteRule ^(.*)$ http://127.0.0.1:PORT/$1 [P,L]
                     ▼
               n8n on 127.0.0.1:PORT  (your user, Node.js from the host or ~/n8n-stack/runtime)
                     ▲
cron (every minute): n8nctl cron → start if down · restart if not answering · rotate logs · scheduled backups
```

```
~/n8n-stack/
├── bin/n8nctl                  the manager (also linked as ~/bin/n8nctl)
├── releases/<version>/         n8n builds, shared by instances
├── runtime/node-vXX/           Node.js, only if the host had no suitable one
├── instances/<name>/
│   ├── instance.conf           n8nctl settings (chmod 600)
│   ├── n8n.env                 generated n8n environment, rewritten on change
│   ├── custom.env              YOUR n8n variables, never overwritten
│   ├── current -> ../../releases/<version>
│   ├── data/.n8n/              database, encryption config, binary data
│   ├── files/                  folder n8n's file nodes may read/write
│   ├── backups/                *.tar.gz
│   └── logs/n8n.log
└── logs/n8nctl.log             watchdog and operations log
```

- **Ports** are 127.0.0.1-only and derived from your user ID so neighbours on the same server rarely collide. They are checked before use and can be changed with `config set port=auto`.
- **Real-time UI updates** use Server-Sent Events, because `.htaccess` proxying cannot carry websockets. On a server where you have root, `--proxy apache` plus the include from `n8nctl proxy show` enables websockets.
- **Updates switch versions instantly**: each version lives in `releases/` and `current` is a symlink, so switching is quick and rollback is one link swap.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `500 Internal Server Error` on the domain | The host blocks proxy rules in `.htaccess`. Run `n8nctl proxy test`. Ask the host to allow `mod_proxy` / `[P]` for your account. |
| `503 Service Unavailable` | n8n is down or still starting: `n8nctl status`, `n8nctl logs`. |
| Site not reachable right after install | DNS not pointing to the server yet, or AutoSSL still issuing the certificate. Wait a few minutes. |
| `crash-loop` in status | n8n failed 5 times in 15 min. Read `n8nctl logs -n 200`, fix the cause (memory, a bad variable), then `n8nctl start`. |
| Out of memory / killed | `n8nctl config set memory=768`. Check your hosting plan's memory limit with `n8nctl doctor`. |
| Port conflict | `n8nctl config set port=auto` |
| Anything else | `n8nctl repair` rewrites config, proxy and cron, and re-downloads missing files. |

## Publishing your own copy

1. Fork or push this repo to GitHub. Replace `ShiponKarmakar/n8n-cpanel` in `README.md` with your `owner/repo`. Release builds stamp it into the scripts automatically.
2. **Actions → n8n bundles → Run workflow.** This builds the prebuilt n8n bundles and the `channels` release. After that it runs every 6 hours and only builds new n8n versions.
3. Tag a release so `releases/latest/download/install.sh` exists:
   ```bash
   git tag v1.0.0 && git push --tags
   ```
   The tag must match `N8NCTL_VERSION` in `n8nctl`.
4. Optional: **Actions → CI → Run workflow** with *e2e* to run a full install/backup/watchdog/uninstall test in a container.

Environment variables:

| Variable | Purpose |
|---|---|
| `N8NCTL_HOME` | Install location (default `~/n8n-stack`) |
| `N8NCTL_START_TIMEOUT` | Seconds to wait for n8n to answer after a start (default 300; raise it on slow hosts) |
| `N8NCTL_STOP_TIMEOUT` | Seconds to wait for a clean stop before forcing it (default 45) |
| `N8NCTL_DB_PASS` | Password for `--db-host` installs, so it doesn't appear on the command line |
| `N8NCTL_REPO`, `N8NCTL_DOWNLOAD_BASE`, `N8NCTL_NODEJS_DIST`, `N8NCTL_NPM_REGISTRY`, `N8NCTL_REF` | Mirrors and testing |

## Development

```bash
bash tests/unit.sh                                   # pure functions, no network
python3 tests/wizard.py                              # the install questions, in a real terminal (pty)
bash tests/integration.sh                            # full lifecycle against a fake n8n + fake cPanel, ~1 min, no network
shellcheck -S warning n8nctl install.sh bundle/build.sh tests/*.sh
bash tests/e2e.sh                                    # real n8n on a Linux box/container, 5–15 min
bash bundle/build.sh --version latest --docker       # build a bundle locally
```

## Security notes

- **Use a domain or subdomain of its own.** n8n takes over the whole web address. If the folder already holds a website, the installer stops and asks; `--replace-site` (or `N8NCTL_REPLACE_SITE=1` for `config set domain=…`) confirms it without a prompt.
- **Create the owner account right after installing.** Until an owner exists, whoever opens the URL first can claim the instance.
- n8n listens on `127.0.0.1` only, but on shared hosting other accounts on the same server can reach that local port directly, bypassing Apache. n8n's own login protects it; this is a property of shared hosting, not something a user-level tool can close.
- Settings files, backups and the n8n data folder are readable only by your user (`chmod 600` / `700`). Backups contain your encryption key and database: keep copies somewhere private.
- Downloads are checked against SHA-256 checksums published in the same GitHub release. That detects corrupted or truncated downloads; it is not a signature.
- The `open` profile lets workflows run shell commands as your cPanel user. Use it only if every editor of your n8n is trusted.

## Limits

- **n8n 2.x only.** n8n's docs say version 3.0 and later are not published to npm, and the task-runner mode used here is deprecated from 3.0. This tool (like any non-Docker install) can run n8n up to the last 2.x release.
- n8n's official way to run is Docker. Running it directly with Node.js works, but n8n logs a warning about it.
- PostgreSQL created through cPanel (`--db postgres` without `--db-host`) has not been tested on a real server yet.
- Shared hosting is fine for personal and small-team workloads. For heavy queues, use a VPS (queue mode with Redis is not set up by this tool).
- The Python Code node is not set up yet; JavaScript works.

## License

MIT — see [LICENSE](LICENSE). n8n itself is licensed by n8n GmbH under the [Sustainable Use License](https://github.com/n8n-io/n8n/blob/master/LICENSE.md).
