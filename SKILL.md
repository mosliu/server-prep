---
name: server-prep
description: >
  Use when preparing Ubuntu or Debian servers over SSH with the standard stack
  previously installed in this workspace: nvm/Node LTS, npm/pnpm, Codex CLI,
  Claude Code, Python pip/uv mirrors, OpenResty, snap Certbot DNS plugins,
  Docker Engine with Compose, UFW rules that allow Docker bridge interfaces,
  higher server connection limits, and MinIO mc.
---

# Server Prep

Use this skill to prepare a fresh or partially configured Ubuntu/Debian server over SSH with the standard stack:

- nvm and Node.js LTS
- npm global tools: `@openai/codex`, `@anthropic-ai/claude-code`, `pnpm`
- Python package sources and `uv`
- OpenResty with `/etc/nginx` compatibility symlink, default self-signed certificate, and Lua hello page
- snap Certbot plus `certbot-dns-dnspod-10935336` and `certbot-dns-cloudflare`
- Docker Engine, Buildx, Compose v2, and a safe `docker-compose` wrapper
- UFW enabled with SSH preserved and Docker bridge ingress/routed traffic allowed
- higher server connection limits for files, TCP backlog, SSH sessions, OpenResty workers, and Docker/OpenResty systemd limits
- MinIO `mc` installed to `/usr/bin/mc`

## Workflow

1. Confirm the target IP/host and SSH access. Default SSH user is whatever `ssh host` resolves to, normally `root` in this environment.
2. Run the bundled script from the skill directory:

```powershell
powershell -ExecutionPolicy Bypass -File C:\Users\user\.codex\skills\server-prep\scripts\prep-server.ps1 -TargetHost 1.2.3.4
```

Useful options:

- `-MirrorMode Auto`: default. Geolocate the target public IPv4 and use China-friendly mirrors only when the target IP is in China. The decision applies to apt, nvm Node/iojs mirrors, npm/pnpm registry, pip/uv index, Docker apt repo, and Docker registry mirrors.
- `-ChinaMirrors`: legacy compatibility flag. In `Auto` mode it is ignored for IPs outside China, so do not use it to force mirrors.
- `-ForceChinaMirrors` or `-MirrorMode China`: force China-friendly mirrors for known China hosts, including private IPs that cannot be geolocated.
- `-MirrorMode Global`: force global/default package sources.
- `-RemoveChinaMirrors`: remove previously configured China mirror settings and restore global defaults for apt, Docker apt repo, npm/pnpm, pip/uv, nvm mirror environment, `.cn-mirrors.sh`, and Docker registry mirrors.
- `-NoCertbot`: skip snap Certbot and DNS plugin installation.
- `-NoOpenResty`: skip OpenResty.
- `-NoDocker`: skip Docker/Compose.
- `-NoUfwDocker`: skip UFW Docker bridge rules.
- `-NoConnectionTuning`: skip connection limit/sysctl/OpenResty/SSH/systemd tuning.
- `-NoMc`: skip MinIO `mc`.
- `-SkipHelloWorld`: skip Docker `hello-world` pull/run validation.

3. Watch for blockers:

- Mirror selection: never configure China mirrors for a public IP that geolocates outside China. This includes Node/npm/pnpm/pip/uv/Docker sources, not only apt. For private IPs such as `172.23.x.x`, auto mode cannot know the country; use `-ForceChinaMirrors` only when the private host is known to be in China.
- Cleaning already configured mirrors: for an overseas host that was previously prepared with China mirrors, run `-RemoveChinaMirrors -MirrorMode Global` and skip unrelated installers as needed.
- Debian 13 `trixie`: OpenResty has no official trixie repository yet. The script uses the official OpenResty Debian `bookworm` repository with `Trusted: yes`.
- Low-memory hosts: Docker/Compose upgrades can pressure 1GB servers. The script creates swap if needed and writes the `docker-compose` wrapper only after removing any existing symlink, so it does not overwrite the Compose plugin.
- UFW and Docker: Docker can create new `br-*` interfaces later. Re-run the script or the UFW portion when new Docker networks are created.
- Certbot plugins: keep the snap flow compatible with the user's baseline commands: `snap install --classic certbot`, `snap install certbot-dns-dnspod-10935336`, `snap set certbot trust-plugin-with-root=ok`, `snap connect certbot:plugin certbot-dns-dnspod-10935336`, and `snap install certbot-dns-cloudflare`. The script also retries plugin installs after setting trust and verifies each plugin with `snap list`.
- Connection tuning: reload SSH only after `sshd -t` passes. Preserve active SSH by allowing port 22 in UFW before enabling/reloading UFW.

4. Verify and report:

- `docker --version`, `docker compose version`, `docker-compose version`
- `openresty -t`, `systemctl is-active openresty`, local HTTP/HTTPS hello page
- `certbot --version`, `snap list` for DNS plugins
- `sysctl net.core.somaxconn`, `sysctl net.ipv4.tcp_max_syn_backlog`, `sshd -T`, and effective `ulimit` values
- `mc --version`
- `ufw status verbose`

## Output Expectations

Summarize per host:

- OS/codename and whether China mirrors were used
- versions installed
- service state for Docker/OpenResty
- Docker `hello-world` result or reason skipped/failed
- Certbot plugin status
- connection limit and `mc` status
- UFW Docker interfaces configured
- any warnings requiring follow-up
