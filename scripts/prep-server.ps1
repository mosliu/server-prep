param(
    [Parameter(Mandatory = $true)]
    [string]$TargetHost,
    [string]$User = "",
    [ValidateSet("Auto", "China", "Global")]
    [string]$MirrorMode = "Auto",
    [switch]$ChinaMirrors,
    [switch]$ForceChinaMirrors,
    [switch]$RemoveChinaMirrors,
    [switch]$NoNodeTools,
    [switch]$NoOpenResty,
    [switch]$NoCertbot,
    [switch]$NoDocker,
    [switch]$NoUfwDocker,
    [switch]$NoConnectionTuning,
    [switch]$NoMc,
    [switch]$SkipHelloWorld,
    [int]$ConnectTimeout = 30
)

$ErrorActionPreference = "Stop"
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$target = if ($User) { "$User@$TargetHost" } else { $TargetHost }

function Resolve-TargetIpv4 {
    param([string]$HostName)

    $parsed = [System.Net.IPAddress]::None
    if ([System.Net.IPAddress]::TryParse($HostName, [ref]$parsed) -and $parsed.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
        return $parsed.ToString()
    }

    try {
        $addresses = [System.Net.Dns]::GetHostAddresses($HostName)
        foreach ($address in $addresses) {
            if ($address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
                return $address.ToString()
            }
        }
    } catch {
        return ""
    }

    return ""
}

function Test-PrivateIpv4 {
    param([string]$Ip)

    $parsed = [System.Net.IPAddress]::None
    if (-not [System.Net.IPAddress]::TryParse($Ip, [ref]$parsed)) {
        return $false
    }
    if ($parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        return $false
    }

    $bytes = $parsed.GetAddressBytes()
    if ($bytes[0] -eq 10) { return $true }
    if ($bytes[0] -eq 127) { return $true }
    if ($bytes[0] -eq 169 -and $bytes[1] -eq 254) { return $true }
    if ($bytes[0] -eq 172 -and $bytes[1] -ge 16 -and $bytes[1] -le 31) { return $true }
    if ($bytes[0] -eq 192 -and $bytes[1] -eq 168) { return $true }
    if ($bytes[0] -eq 100 -and $bytes[1] -ge 64 -and $bytes[1] -le 127) { return $true }
    return $false
}

function Get-IpCountryCode {
    param([string]$Ip)

    if (-not $Ip -or (Test-PrivateIpv4 $Ip)) {
        return ""
    }

    $encodedIp = [Uri]::EscapeDataString($Ip)
    $uris = @(
        "https://api.country.is/$encodedIp",
        "https://ipinfo.io/$encodedIp/json",
        "https://ipapi.co/$encodedIp/country/"
    )

    foreach ($uri in $uris) {
        try {
            $response = Invoke-RestMethod -Uri $uri -TimeoutSec 8 -ErrorAction Stop
            $country = ""
            if ($response -is [string]) {
                $country = $response.Trim()
            } elseif ($response.country) {
                $country = [string]$response.country
            } elseif ($response.countryCode) {
                $country = [string]$response.countryCode
            }

            $country = $country.Trim().ToUpperInvariant()
            if ($country -match '^[A-Z]{2}$') {
                return $country
            }
        } catch {
            continue
        }
    }

    return ""
}

function Resolve-ChinaMirrorDecision {
    param(
        [string]$HostName,
        [string]$RequestedMirrorMode,
        [bool]$LegacyChinaMirrors,
        [bool]$ForceChina
    )

    if ($ForceChina) {
        return [pscustomobject]@{
            UseChina = $true
            TargetIp = (Resolve-TargetIpv4 $HostName)
            Country = "FORCED"
            Reason = "forced by -ForceChinaMirrors"
        }
    }

    if ($RequestedMirrorMode -eq "China") {
        return [pscustomobject]@{
            UseChina = $true
            TargetIp = (Resolve-TargetIpv4 $HostName)
            Country = "FORCED"
            Reason = "forced by -MirrorMode China"
        }
    }

    if ($RequestedMirrorMode -eq "Global") {
        return [pscustomobject]@{
            UseChina = $false
            TargetIp = (Resolve-TargetIpv4 $HostName)
            Country = "GLOBAL"
            Reason = "forced by -MirrorMode Global"
        }
    }

    $targetIp = Resolve-TargetIpv4 $HostName
    if (-not $targetIp) {
        return [pscustomobject]@{
            UseChina = $false
            TargetIp = ""
            Country = "UNKNOWN"
            Reason = "could not resolve target IPv4"
        }
    }

    if (Test-PrivateIpv4 $targetIp) {
        return [pscustomobject]@{
            UseChina = $false
            TargetIp = $targetIp
            Country = "PRIVATE"
            Reason = "private IP cannot be geolocated; use -ForceChinaMirrors for known China private hosts"
        }
    }

    $country = Get-IpCountryCode $targetIp
    if ($country -eq "CN") {
        return [pscustomobject]@{
            UseChina = $true
            TargetIp = $targetIp
            Country = $country
            Reason = "target IP geolocates to CN"
        }
    }

    if (-not $country) {
        $country = "UNKNOWN"
    }

    $reason = "target IP geolocates outside CN"
    if ($LegacyChinaMirrors) {
        $reason = "ignored -ChinaMirrors because target IP is not CN"
    }

    return [pscustomobject]@{
        UseChina = $false
        TargetIp = $targetIp
        Country = $country
        Reason = $reason
    }
}

$mirrorDecision = Resolve-ChinaMirrorDecision -HostName $TargetHost -RequestedMirrorMode $MirrorMode -LegacyChinaMirrors $ChinaMirrors.IsPresent -ForceChina $ForceChinaMirrors.IsPresent
$china = if ($mirrorDecision.UseChina) { "1" } else { "0" }
Write-Host ("server-prep mirror_decision: china_mirrors={0} target_ip={1} country={2} reason={3}" -f $china, $mirrorDecision.TargetIp, $mirrorDecision.Country, $mirrorDecision.Reason)

$removeChinaMirrorsFlag = if ($RemoveChinaMirrors) { "1" } else { "0" }
$installNode = if ($NoNodeTools) { "0" } else { "1" }
$installOpenResty = if ($NoOpenResty) { "0" } else { "1" }
$installCertbot = if ($NoCertbot) { "0" } else { "1" }
$installDocker = if ($NoDocker) { "0" } else { "1" }
$configureUfwDocker = if ($NoUfwDocker) { "0" } else { "1" }
$configureConnectionTuning = if ($NoConnectionTuning) { "0" } else { "1" }
$installMc = if ($NoMc) { "0" } else { "1" }
$runHelloWorld = if ($SkipHelloWorld) { "0" } else { "1" }

$remoteTemplate = @'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export SERVER_PREP_CHINA="__SERVER_PREP_CHINA__"
export SERVER_PREP_REMOVE_CHINA_MIRRORS="__SERVER_PREP_REMOVE_CHINA_MIRRORS__"
export SERVER_PREP_NODE="__SERVER_PREP_NODE__"
export SERVER_PREP_OPENRESTY="__SERVER_PREP_OPENRESTY__"
export SERVER_PREP_CERTBOT="__SERVER_PREP_CERTBOT__"
export SERVER_PREP_DOCKER="__SERVER_PREP_DOCKER__"
export SERVER_PREP_UFW_DOCKER="__SERVER_PREP_UFW_DOCKER__"
export SERVER_PREP_CONNECTION_TUNING="__SERVER_PREP_CONNECTION_TUNING__"
export SERVER_PREP_MC="__SERVER_PREP_MC__"
export SERVER_PREP_HELLO_WORLD="__SERVER_PREP_HELLO_WORLD__"

log() { printf '\n==> %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

as_root_check() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "server-prep requires root or passwordless root SSH for this workflow" >&2
    exit 1
  fi
}

detect_os() {
  . /etc/os-release
  OS_ID="${ID:-}"
  OS_NAME="${PRETTY_NAME:-unknown}"
  OS_CODENAME="${VERSION_CODENAME:-}"
  if [ -z "$OS_CODENAME" ]; then
    OS_CODENAME="$(grep -Po 'VERSION="[0-9]+ \(\K[^)]+' /etc/os-release || true)"
  fi
  ARCH="$(dpkg --print-architecture)"
  printf 'HOST=%s\n' "$(hostname -f 2>/dev/null || hostname)"
  printf 'OS=%s\n' "$OS_NAME"
  printf 'ID=%s CODENAME=%s ARCH=%s\n' "$OS_ID" "$OS_CODENAME" "$ARCH"
}

remove_china_mirrors_if_requested() {
  [ "$SERVER_PREP_REMOVE_CHINA_MIRRORS" = "1" ] || return 0
  log "Removing China mirror configuration"
  backup_dir="/root/.server-prep-backups/remove-china-mirrors-$(date +%Y%m%d%H%M%S)"
  mkdir -p "$backup_dir"

  if [ "$OS_ID" = "ubuntu" ]; then
    global_apt_url="http://archive.ubuntu.com/ubuntu/"
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
      [ -f "$f" ] || continue
      cp -a "$f" "$backup_dir/$(basename "$f").bak" || true
      case "$f" in
        *docker.list|*openresty.list|*droplet-agent.list|*digitalocean-agent.list) continue ;;
      esac
      sed -i \
        -e "s#https://mirrors.ustc.edu.cn/ubuntu/?#$global_apt_url#g" \
        -e "s#http://mirrors.ustc.edu.cn/ubuntu/?#$global_apt_url#g" \
        -e "s#https://mirrors.tuna.tsinghua.edu.cn/ubuntu/?#$global_apt_url#g" \
        -e "s#http://mirrors.tuna.tsinghua.edu.cn/ubuntu/?#$global_apt_url#g" \
        "$f"
    done
  elif [ "$OS_ID" = "debian" ]; then
    global_apt_url="http://deb.debian.org/debian/"
    security_apt_url="http://security.debian.org/debian-security/"
    [ -f /etc/apt/mirrors/debian.list ] && cp -a /etc/apt/mirrors/debian.list "$backup_dir/debian.list.bak" && printf '%s\n' "$global_apt_url" > /etc/apt/mirrors/debian.list
    [ -f /etc/apt/mirrors/debian-security.list ] && cp -a /etc/apt/mirrors/debian-security.list "$backup_dir/debian-security.list.bak" && printf '%s\n' "$security_apt_url" > /etc/apt/mirrors/debian-security.list
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
      [ -f "$f" ] || continue
      cp -a "$f" "$backup_dir/$(basename "$f").bak" || true
      case "$f" in
        *docker.list|*openresty.list|*openresty.sources|*droplet-agent.list|*digitalocean-agent.list) continue ;;
      esac
      sed -i \
        -e "s#https://mirrors.ustc.edu.cn/debian/?#$global_apt_url#g" \
        -e "s#http://mirrors.ustc.edu.cn/debian/?#$global_apt_url#g" \
        -e "s#https://mirrors.tuna.tsinghua.edu.cn/debian/?#$global_apt_url#g" \
        -e "s#http://mirrors.tuna.tsinghua.edu.cn/debian/?#$global_apt_url#g" \
        -e "s#https://mirrors.ustc.edu.cn/debian-security/?#$security_apt_url#g" \
        -e "s#http://mirrors.ustc.edu.cn/debian-security/?#$security_apt_url#g" \
        -e "s#https://mirrors.tuna.tsinghua.edu.cn/debian-security/?#$security_apt_url#g" \
        -e "s#http://mirrors.tuna.tsinghua.edu.cn/debian-security/?#$security_apt_url#g" \
        "$f"
    done
  fi

  if [ -f /etc/apt/sources.list.d/docker.list ]; then
    cp -a /etc/apt/sources.list.d/docker.list "$backup_dir/docker.list.bak" || true
    sed -i \
      -e 's#https://mirrors.tuna.tsinghua.edu.cn/docker-ce/linux/#https://download.docker.com/linux/#g' \
      -e 's#http://mirrors.tuna.tsinghua.edu.cn/docker-ce/linux/#https://download.docker.com/linux/#g' \
      /etc/apt/sources.list.d/docker.list
  fi

  for env_file in "$HOME/.server-prep-env.sh" "$HOME/.cn-mirrors.sh"; do
    [ -f "$env_file" ] || continue
    cp -a "$env_file" "$backup_dir/$(basename "$env_file").bak" || true
    sed -i \
      -e 's#https://registry.npmmirror.com#https://registry.npmjs.org#g' \
      -e 's#https://npmmirror.com/mirrors/node#https://nodejs.org/dist#g' \
      -e 's#https://npmmirror.com/mirrors/iojs#https://iojs.org/dist#g' \
      -e 's#default-index[[:space:]]*=#index-url =#g' \
      -e 's#https://pypi.tuna.tsinghua.edu.cn/simple#https://pypi.org/simple#g' \
      -e 's#pypi.tuna.tsinghua.edu.cn#pypi.org#g' \
      "$env_file"
  done
  if [ -d "$HOME/.nvm/.git" ] && have git; then
    git -C "$HOME/.nvm" remote set-url origin https://github.com/nvm-sh/nvm.git || true
  fi

  bash -lc '[ -s "$HOME/.nvm-codex-loader.sh" ] && . "$HOME/.nvm-codex-loader.sh"; command -v npm >/dev/null 2>&1 && npm config set registry https://registry.npmjs.org --global || true'
  bash -lc '[ -s "$HOME/.nvm-codex-loader.sh" ] && . "$HOME/.nvm-codex-loader.sh"; command -v pnpm >/dev/null 2>&1 && pnpm config set registry https://registry.npmjs.org || true'

  for f in /etc/pip.conf /etc/xdg/pip/pip.conf "$HOME/.config/pip/pip.conf"; do
    [ -f "$f" ] || continue
    cp -a "$f" "$backup_dir/$(echo "$f" | tr '/ ' '__').bak" || true
    sed -i \
      -e 's#https://pypi.tuna.tsinghua.edu.cn/simple#https://pypi.org/simple#g' \
      -e 's#trusted-host = pypi.tuna.tsinghua.edu.cn#trusted-host = pypi.org#g' \
      "$f"
  done
  if [ -f "$HOME/.config/uv/uv.toml" ]; then
    cp -a "$HOME/.config/uv/uv.toml" "$backup_dir/uv.toml.bak" || true
    sed -i \
      -e 's#default-index[[:space:]]*=#index-url =#g' \
      -e 's#https://pypi.tuna.tsinghua.edu.cn/simple#https://pypi.org/simple#g' \
      "$HOME/.config/uv/uv.toml"
  fi

  if [ -f /etc/docker/daemon.json ]; then
    cp -a /etc/docker/daemon.json "$backup_dir/daemon.json.bak" || true
    if have python3; then
      python3 - <<'EOF_DOCKER_JSON'
import json
from pathlib import Path

path = Path("/etc/docker/daemon.json")
try:
    data = json.loads(path.read_text() or "{}")
except Exception:
    data = {}

changed = False
known = {
    "https://docker.m.daocloud.io",
    "https://dockerproxy.com",
    "https://mirror.baidubce.com",
}

if isinstance(data, dict) and isinstance(data.get("registry-mirrors"), list):
    old = data["registry-mirrors"]
    new = [mirror for mirror in old if mirror not in known]
    if new != old:
        changed = True
        if new:
            data["registry-mirrors"] = new
        else:
            del data["registry-mirrors"]

if changed:
    if data:
        path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
    else:
        path.write_text("{}\n")
EOF_DOCKER_JSON
      systemctl restart docker >/dev/null 2>&1 || true
    fi
  fi

  printf 'remove_china_mirrors_backup=%s\n' "$backup_dir"
}

configure_apt_mirrors_if_china() {
  [ "$SERVER_PREP_CHINA" = "1" ] || return 0
  log "Configuring China-friendly apt mirrors where applicable"
  backup_dir="/root/.server-prep-backups/apt-$(date +%Y%m%d%H%M%S)"
  mkdir -p "$backup_dir"
  for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources /etc/apt/mirrors/*.list; do
    [ -f "$f" ] || continue
    cp -a "$f" "$backup_dir/$(basename "$f").bak" || true
  done

  if [ "$OS_ID" = "debian" ]; then
    if [ -f /etc/apt/mirrors/debian.list ]; then
      printf '%s\n' "https://mirrors.ustc.edu.cn/debian/" > /etc/apt/mirrors/debian.list
    fi
    if [ -f /etc/apt/mirrors/debian-security.list ]; then
      printf '%s\n' "https://mirrors.ustc.edu.cn/debian-security/" > /etc/apt/mirrors/debian-security.list
    fi
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
      [ -f "$f" ] || continue
      case "$f" in
        *docker.list|*openresty.list|*openresty.sources|*droplet-agent.list|*digitalocean-agent.list) continue ;;
      esac
      sed -i \
        -e 's#http://deb.debian.org/debian/?#https://mirrors.ustc.edu.cn/debian/#g' \
        -e 's#https://deb.debian.org/debian/?#https://mirrors.ustc.edu.cn/debian/#g' \
        -e 's#http://ftp.debian.org/debian/?#https://mirrors.ustc.edu.cn/debian/#g' \
        -e 's#https://ftp.debian.org/debian/?#https://mirrors.ustc.edu.cn/debian/#g' \
        -e 's#http://security.debian.org/debian-security/?#https://mirrors.ustc.edu.cn/debian-security/#g' \
        -e 's#https://security.debian.org/debian-security/?#https://mirrors.ustc.edu.cn/debian-security/#g' \
        "$f"
    done
  elif [ "$OS_ID" = "ubuntu" ]; then
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
      [ -f "$f" ] || continue
      case "$f" in
        *docker.list|*openresty.list|*droplet-agent.list|*digitalocean-agent.list) continue ;;
      esac
      sed -i \
        -e 's#http://archive.ubuntu.com/ubuntu/?#https://mirrors.ustc.edu.cn/ubuntu/#g' \
        -e 's#http://security.ubuntu.com/ubuntu/?#https://mirrors.ustc.edu.cn/ubuntu/#g' \
        -e 's#http://azure.archive.ubuntu.com/ubuntu/?#https://mirrors.ustc.edu.cn/ubuntu/#g' \
        -e 's#http://mirrors.digitalocean.com/ubuntu/?#https://mirrors.ustc.edu.cn/ubuntu/#g' \
        "$f"
    done
  fi
  printf 'apt_backup=%s\n' "$backup_dir"
}

configure_package_source_environment() {
  log "Configuring package source environment"
  if [ "$SERVER_PREP_CHINA" = "1" ]; then
    NPM_REGISTRY="https://registry.npmmirror.com"
    NODE_MIRROR="https://npmmirror.com/mirrors/node"
    IOJS_MIRROR="https://npmmirror.com/mirrors/iojs"
    PYPI_INDEX="https://pypi.tuna.tsinghua.edu.cn/simple"
    PYPI_HOST="pypi.tuna.tsinghua.edu.cn"
    NVM_REMOTE="https://gitee.com/mirrors/nvm.git"
  else
    NPM_REGISTRY="https://registry.npmjs.org"
    NODE_MIRROR="https://nodejs.org/dist"
    IOJS_MIRROR="https://iojs.org/dist"
    PYPI_INDEX="https://pypi.org/simple"
    PYPI_HOST="pypi.org"
    NVM_REMOTE="https://github.com/nvm-sh/nvm.git"
  fi

  export NVM_NODEJS_ORG_MIRROR="$NODE_MIRROR"
  export NVM_IOJS_ORG_MIRROR="$IOJS_MIRROR"
  export npm_config_registry="$NPM_REGISTRY"
  export PIP_INDEX_URL="$PYPI_INDEX"
  export PIP_TRUSTED_HOST="$PYPI_HOST"
  export UV_INDEX_URL="$PYPI_INDEX"
  export PNPM_HOME="$HOME/.local/share/pnpm"
  case ":$PATH:" in
    *":$PNPM_HOME:"*) ;;
    *) export PATH="$PNPM_HOME:$PATH" ;;
  esac

  cat > "$HOME/.server-prep-env.sh" <<EOF_ENV
export NVM_NODEJS_ORG_MIRROR="$NODE_MIRROR"
export NVM_IOJS_ORG_MIRROR="$IOJS_MIRROR"
export npm_config_registry="$NPM_REGISTRY"
export PIP_INDEX_URL="$PYPI_INDEX"
export PIP_TRUSTED_HOST="$PYPI_HOST"
export UV_INDEX_URL="$PYPI_INDEX"
export PNPM_HOME="\$HOME/.local/share/pnpm"
case ":\$PATH:" in
  *":\$PNPM_HOME:"*) ;;
  *) export PATH="\$PNPM_HOME:\$PATH" ;;
esac
EOF_ENV

  # Backward compatibility for earlier manual provisioning that sourced this file.
  cat > "$HOME/.cn-mirrors.sh" <<'EOF_COMPAT'
[ -s "$HOME/.server-prep-env.sh" ] && . "$HOME/.server-prep-env.sh"
EOF_COMPAT

  cat > "$HOME/.nvm-codex-loader.sh" <<'EOF_LOADER'
[ -s "$HOME/.server-prep-env.sh" ] && . "$HOME/.server-prep-env.sh"
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && . "$NVM_DIR/bash_completion"
EOF_LOADER

  for profile in "$HOME/.profile" "$HOME/.bashrc"; do
    touch "$profile"
    grep -q '.nvm-codex-loader.sh' "$profile" || cat >> "$profile" <<'EOF_PROFILE'

# Server-prep nvm and package source environment.
[ -s "$HOME/.nvm-codex-loader.sh" ] && . "$HOME/.nvm-codex-loader.sh"
EOF_PROFILE
  done

  if [ -d "$HOME/.nvm/.git" ] && have git; then
    git -C "$HOME/.nvm" remote set-url origin "$NVM_REMOTE" || true
  fi

  bash -lc '[ -s "$HOME/.nvm-codex-loader.sh" ] && . "$HOME/.nvm-codex-loader.sh"; command -v npm >/dev/null 2>&1 && npm config set registry "$npm_config_registry" --global || true'
  bash -lc '[ -s "$HOME/.nvm-codex-loader.sh" ] && . "$HOME/.nvm-codex-loader.sh"; command -v pnpm >/dev/null 2>&1 && pnpm config set registry "$npm_config_registry" || true'

  printf 'source_mode=%s npm=%s node_mirror=%s pypi=%s\n' "$SERVER_PREP_CHINA" "$NPM_REGISTRY" "$NODE_MIRROR" "$PYPI_INDEX"
}

install_base_packages() {
  log "Installing base packages"
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates curl wget git gnupg openssl xz-utils build-essential python3 python3-pip python3-venv lsb-release ufw
}

configure_python_uv_sources() {
  log "Configuring Python, pip, and uv sources"
  if [ "$SERVER_PREP_CHINA" = "1" ]; then
    PYPI_INDEX="https://pypi.tuna.tsinghua.edu.cn/simple"
    PYPI_HOST="pypi.tuna.tsinghua.edu.cn"
  else
    PYPI_INDEX="https://pypi.org/simple"
    PYPI_HOST="pypi.org"
  fi
  mkdir -p /etc/xdg/pip "$HOME/.config/pip" "$HOME/.config/uv"
  for f in /etc/pip.conf /etc/xdg/pip/pip.conf "$HOME/.config/pip/pip.conf"; do
    cat > "$f" <<EOF_PIP
[global]
index-url = $PYPI_INDEX
trusted-host = $PYPI_HOST
timeout = 120
EOF_PIP
  done
  cat > "$HOME/.config/uv/uv.toml" <<EOF_UV
index-url = "$PYPI_INDEX"
native-tls = true
EOF_UV
  if [ ! -x /opt/uv/bin/pip ]; then
    python3 -m venv /opt/uv
  fi
  /opt/uv/bin/python -m pip install --upgrade pip
  /opt/uv/bin/pip install --upgrade uv
  ln -sf /opt/uv/bin/uv /usr/local/bin/uv
}

install_node_tools() {
  [ "$SERVER_PREP_NODE" = "1" ] || return 0
  log "Installing nvm, Node LTS, Codex, Claude Code, and pnpm"
  if [ "$SERVER_PREP_CHINA" = "1" ]; then
    NPM_REGISTRY="https://registry.npmmirror.com"
    NODE_MIRROR="https://npmmirror.com/mirrors/node"
    IOJS_MIRROR="https://npmmirror.com/mirrors/iojs"
    NVM_REMOTE_PRIMARY="https://gitee.com/mirrors/nvm.git"
  else
    NPM_REGISTRY="https://registry.npmjs.org"
    NODE_MIRROR="https://nodejs.org/dist"
    IOJS_MIRROR="https://iojs.org/dist"
    NVM_REMOTE_PRIMARY="https://github.com/nvm-sh/nvm.git"
  fi
  NVM_REMOTE_FALLBACK="https://github.com/nvm-sh/nvm.git"
  export NVM_NODEJS_ORG_MIRROR="$NODE_MIRROR"
  export NVM_IOJS_ORG_MIRROR="$IOJS_MIRROR"
  export NVM_DIR="$HOME/.nvm"

  if timeout 20 git ls-remote --heads "$NVM_REMOTE_PRIMARY" >/dev/null 2>&1; then
    NVM_REMOTE="$NVM_REMOTE_PRIMARY"
  else
    NVM_REMOTE="$NVM_REMOTE_FALLBACK"
  fi
  NVM_VERSION="$(timeout 30 git ls-remote --tags --refs "$NVM_REMOTE" 'refs/tags/v*' 2>/dev/null | sed 's#.*refs/tags/##' | sort -V | tail -n 1 || true)"
  [ -n "$NVM_VERSION" ] || NVM_VERSION="v0.40.5"
  if [ -d "$NVM_DIR/.git" ]; then
    git -C "$NVM_DIR" remote set-url origin "$NVM_REMOTE" || true
    git -C "$NVM_DIR" fetch --tags --force origin
    git -C "$NVM_DIR" checkout -q "$NVM_VERSION" || true
  else
    rm -rf "$NVM_DIR"
    git clone --depth 1 --branch "$NVM_VERSION" "$NVM_REMOTE" "$NVM_DIR" || git clone --depth 1 "$NVM_REMOTE" "$NVM_DIR"
  fi
  . "$NVM_DIR/nvm.sh"
  nvm install --lts
  nvm alias default 'lts/*'
  nvm use default
  npm config delete disturl --global >/dev/null 2>&1 || true
  npm config set registry "$NPM_REGISTRY" --global
  npm config set fetch-retries 5 --global
  npm config set fetch-retry-maxtimeout 120000 --global
  npm config set fund false --global
  npm config set audit false --global
  npm install -g @openai/codex@latest @anthropic-ai/claude-code@latest pnpm@latest
  mkdir -p "$HOME/.local/share/pnpm"
  pnpm config set registry "$NPM_REGISTRY" || true
  pnpm config set global-bin-dir "$HOME/.local/share/pnpm" || true
  pnpm config set global-dir "$HOME/.local/share/pnpm/global" || true
}

install_openresty() {
  [ "$SERVER_PREP_OPENRESTY" = "1" ] || return 0
  log "Installing and configuring OpenResty"
  rm -f /etc/apt/sources.list.d/openresty.list
  wget -qO /tmp/openresty-pubkey.gpg https://openresty.org/package/pubkey.gpg
  gpg --dearmor < /tmp/openresty-pubkey.gpg > /usr/share/keyrings/openresty.gpg
  chmod 0644 /usr/share/keyrings/openresty.gpg
  if [ "$OS_ID" = "ubuntu" ]; then
    printf 'deb [signed-by=/usr/share/keyrings/openresty.gpg] http://openresty.org/package/ubuntu %s main\n' "$OS_CODENAME" > /etc/apt/sources.list.d/openresty.list
  else
    repo_codename="$OS_CODENAME"
    [ "$repo_codename" = "trixie" ] && repo_codename="bookworm"
    if [ "$OS_CODENAME" = "trixie" ]; then
      cat > /etc/apt/sources.list.d/openresty.sources <<EOF_OR
Types: deb
URIs: http://openresty.org/package/debian
Suites: $repo_codename
Components: openresty
Trusted: yes
EOF_OR
    else
      printf 'deb [signed-by=/usr/share/keyrings/openresty.gpg] http://openresty.org/package/debian %s openresty\n' "$repo_codename" > /etc/apt/sources.list.d/openresty.list
    fi
  fi
  apt-get update || true
  apt-get install -y openresty
  mkdir -p /usr/local/openresty/nginx/conf/conf.d /usr/local/openresty/nginx/conf/sites-enabled /usr/local/openresty/nginx/conf/sites-available /var/log/nginx
  conf="/usr/local/openresty/nginx/conf/nginx.conf"
  [ -f "$conf" ] && [ ! -f "$conf.bak" ] && cp -a "$conf" "$conf.bak"
  [ -f "$conf" ] && cp -a "$conf" "$conf.bak.$(date +%Y%m%d_%H%M%S)"
  if [ -L /etc/nginx ]; then rm -f /etc/nginx; elif [ -d /etc/nginx ]; then mv /etc/nginx "/etc/nginx_backup_$(date +%Y%m%d_%H%M%S)"; fi
  ln -s /usr/local/openresty/nginx/conf /etc/nginx
  mkdir -p /etc/nginx/ssl
  openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
    -keyout /etc/nginx/ssl/default.key \
    -out /etc/nginx/ssl/default.crt \
    -subj "/CN=default.openresty.local" \
    -addext "subjectAltName=DNS:default.openresty.local,IP:127.0.0.1" >/tmp/openresty-openssl.log 2>&1
  chmod 0600 /etc/nginx/ssl/default.key
  chmod 0644 /etc/nginx/ssl/default.crt
  cat > "$conf" <<'EOF_NGINX'
worker_processes  auto;
worker_rlimit_nofile 1048576;
events {
    worker_connections  65535;
    multi_accept on;
}
http {
    include       mime.types;
    default_type  application/octet-stream;

    log_format  main  '$remote_addr - $remote_user [$time_local] "$request" '
                      '$status $body_bytes_sent "$http_referer" '
                      '"$http_user_agent" "$http_x_forwarded_for"';

    access_log /var/log/nginx/access.log  main;
    error_log /var/log/nginx/error.log;

    sendfile        on;
    keepalive_timeout  65;
    server_tokens off;
    gzip  on;

    server {
        listen 80 default_server;
        listen [::]:80 default_server;
        listen 443 ssl default_server;
        listen [::]:443 ssl default_server;
        server_name _;
        ssl_certificate /etc/nginx/ssl/default.crt;
        ssl_certificate_key /etc/nginx/ssl/default.key;
        location / {
            default_type text/html;
            content_by_lua 'ngx.say("<p>Hello, World!</p>")';
        }
        error_page   500 502 503 504  /50x.html;
        location = /50x.html {
            root   html;
        }
    }
    include conf.d/*.conf;
    include sites-enabled/*;
}
EOF_NGINX
  grep -q "alias nginx='openresty'" "$HOME/.bashrc" 2>/dev/null || printf "\nalias nginx='openresty'\n" >> "$HOME/.bashrc"
  cat > "$HOME/.vimrc" <<'EOF_VIM'
filetype plugin indent on
set tabstop=4
set shiftwidth=4
set expandtab
EOF_VIM
  touch "$HOME/.screenrc"
  grep -q 'termcapinfo xterm ti@:te@' "$HOME/.screenrc" || printf 'termcapinfo xterm ti@:te@\n' >> "$HOME/.screenrc"
  openresty -t
  systemctl enable openresty
  systemctl restart openresty
}

install_certbot() {
  [ "$SERVER_PREP_CERTBOT" = "1" ] || return 0
  log "Installing snap Certbot and DNS plugins"
  if ! have snap; then
    apt-get update
    apt-get install -y snapd
  fi
  systemctl enable --now snapd.socket
  systemctl start snapd || true
  mkdir -p /snap
  ln -sfn /var/lib/snapd/snap /snap
  cat > /etc/profile.d/snap-bin-path.sh <<'EOF_SNAP'
case ":$PATH:" in
  *:/snap/bin:*) ;;
  *) export PATH="/snap/bin:$PATH" ;;
esac
EOF_SNAP
  export PATH="/snap/bin:$PATH"
  for i in $(seq 1 60); do snap version >/dev/null 2>&1 && break; sleep 2; done
  snap install core || snap refresh core || true
  snap install --classic certbot || snap refresh certbot --classic
  ln -sf /snap/bin/certbot /usr/bin/certbot

  install_certbot_plugin() {
    plugin="$1"
    snap set certbot trust-plugin-with-root=ok
    if snap list "$plugin" >/dev/null 2>&1; then
      snap refresh "$plugin" || true
    else
      snap install "$plugin" || {
        snap set certbot trust-plugin-with-root=ok
        snap install "$plugin"
      }
    fi
    snap connect "certbot:plugin" "$plugin" || true
    snap list "$plugin" >/dev/null
  }

  snap set certbot trust-plugin-with-root=ok
  install_certbot_plugin certbot-dns-dnspod-10935336
  install_certbot_plugin certbot-dns-cloudflare
}

configure_connection_limits() {
  [ "$SERVER_PREP_CONNECTION_TUNING" = "1" ] || return 0
  log "Increasing server connection limits"
  cat > /etc/sysctl.d/99-server-prep-connections.conf <<'EOF_SYSCTL'
fs.file-max = 2097152
fs.nr_open = 2097152
net.core.somaxconn = 65535
net.core.netdev_max_backlog = 250000
net.ipv4.tcp_max_syn_backlog = 65535
net.ipv4.ip_local_port_range = 1024 65535
net.ipv4.tcp_fin_timeout = 15
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_keepalive_time = 600
net.ipv4.tcp_keepalive_intvl = 30
net.ipv4.tcp_keepalive_probes = 5
EOF_SYSCTL
  sysctl --system >/tmp/server-prep-sysctl.log 2>&1 || {
    cat /tmp/server-prep-sysctl.log >&2
    return 1
  }

  mkdir -p /etc/security/limits.d /etc/systemd/system.conf.d /etc/systemd/user.conf.d
  cat > /etc/security/limits.d/99-server-prep-nofile.conf <<'EOF_LIMITS'
* soft nofile 1048576
* hard nofile 1048576
root soft nofile 1048576
root hard nofile 1048576
* soft nproc 1048576
* hard nproc 1048576
root soft nproc 1048576
root hard nproc 1048576
EOF_LIMITS
  cat > /etc/systemd/system.conf.d/99-server-prep-limits.conf <<'EOF_SYSTEM_LIMITS'
[Manager]
DefaultLimitNOFILE=1048576
DefaultLimitNPROC=1048576
EOF_SYSTEM_LIMITS
  cat > /etc/systemd/user.conf.d/99-server-prep-limits.conf <<'EOF_USER_LIMITS'
[Manager]
DefaultLimitNOFILE=1048576
DefaultLimitNPROC=1048576
EOF_USER_LIMITS

  if [ -d /etc/systemd/system/openresty.service.d ] || systemctl list-unit-files openresty.service >/dev/null 2>&1; then
    mkdir -p /etc/systemd/system/openresty.service.d
    cat > /etc/systemd/system/openresty.service.d/99-server-prep-limits.conf <<'EOF_OPENRESTY_LIMITS'
[Service]
LimitNOFILE=1048576
LimitNPROC=1048576
EOF_OPENRESTY_LIMITS
  fi
  if [ -d /etc/systemd/system/docker.service.d ] || systemctl list-unit-files docker.service >/dev/null 2>&1; then
    mkdir -p /etc/systemd/system/docker.service.d
    cat > /etc/systemd/system/docker.service.d/99-server-prep-limits.conf <<'EOF_DOCKER_LIMITS'
[Service]
LimitNOFILE=1048576
LimitNPROC=1048576
EOF_DOCKER_LIMITS
  fi

  mkdir -p /etc/ssh/sshd_config.d
  cat > /etc/ssh/sshd_config.d/99-server-prep-connections.conf <<'EOF_SSHD_CONN'
MaxSessions 100
MaxStartups 100:30:200
ClientAliveInterval 60
ClientAliveCountMax 3
LoginGraceTime 30
EOF_SSHD_CONN
  sshd -t
  systemctl reload ssh >/dev/null 2>&1 || systemctl reload sshd >/dev/null 2>&1 || true

  openresty_conf="/usr/local/openresty/nginx/conf/nginx.conf"
  if [ -f "$openresty_conf" ]; then
    cp -a "$openresty_conf" "$openresty_conf.connection-bak.$(date +%Y%m%d_%H%M%S)"
    sed -i -E 's/^worker_processes[[:space:]]+.*/worker_processes  auto;/' "$openresty_conf"
    if grep -q '^worker_rlimit_nofile' "$openresty_conf"; then
      sed -i -E 's/^worker_rlimit_nofile[[:space:]]+.*/worker_rlimit_nofile 1048576;/' "$openresty_conf"
    else
      sed -i '/^worker_processes/a worker_rlimit_nofile 1048576;' "$openresty_conf"
    fi
    sed -i -E 's/worker_connections[[:space:]]+[0-9]+;/worker_connections  65535;/' "$openresty_conf"
    grep -q 'multi_accept on;' "$openresty_conf" || sed -i '/worker_connections[[:space:]]\+[0-9]\+;/a\    multi_accept on;' "$openresty_conf"
    if have openresty; then
      openresty -t
      systemctl daemon-reload
      systemctl restart openresty || true
    else
      systemctl daemon-reload
    fi
  else
    systemctl daemon-reload
  fi
  systemctl try-restart docker >/dev/null 2>&1 || true
  ulimit -n 1048576 || true
}

install_minio_mc() {
  [ "$SERVER_PREP_MC" = "1" ] || return 0
  log "Installing MinIO mc"
  case "$(uname -m)" in
    x86_64|amd64) mc_platform="linux-amd64" ;;
    aarch64|arm64) mc_platform="linux-arm64" ;;
    *) echo "unsupported mc architecture: $(uname -m)" >&2; return 1 ;;
  esac
  tmp_mc="$(mktemp)"
  wget -qO "$tmp_mc" "https://dl.min.io/aistor/mc/release/$mc_platform/mc"
  install -m 0755 "$tmp_mc" /usr/bin/mc
  rm -f "$tmp_mc"
  /usr/bin/mc --version
}

ensure_swap_for_small_hosts() {
  mem_kb="$(awk '/MemTotal:/ {print $2}' /proc/meminfo)"
  if [ "${mem_kb:-0}" -lt 1500000 ] && [ ! -f /swapfile ]; then
    log "Creating swapfile for low-memory host"
    fallocate -l 1G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=1024
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    grep -q '^/swapfile ' /etc/fstab || printf '/swapfile none swap sw 0 0\n' >> /etc/fstab
  elif [ -f /swapfile ]; then
    swapon --show | grep -q '/swapfile' || swapon /swapfile || true
  fi
}

install_docker() {
  [ "$SERVER_PREP_DOCKER" = "1" ] || return 0
  log "Installing Docker Engine and Compose"
  ensure_swap_for_small_hosts
  for pkg in docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc; do
    apt-get remove -y "$pkg" >/dev/null 2>&1 || true
  done
  install -m 0755 -d /etc/apt/keyrings
  if [ "$OS_ID" = "ubuntu" ]; then
    docker_path="ubuntu"
    repo_codename="$OS_CODENAME"
  else
    docker_path="debian"
    repo_codename="$OS_CODENAME"
    [ "$repo_codename" = "trixie" ] && repo_codename="bookworm"
  fi
  primary="https://download.docker.com/linux/$docker_path"
  mirror="https://mirrors.tuna.tsinghua.edu.cn/docker-ce/linux/$docker_path"
  repo="$primary"
  if [ "$SERVER_PREP_CHINA" = "1" ]; then
    repo="$mirror"
  fi
  if ! curl -fsSL "$repo/gpg" -o /tmp/docker.gpg; then
    repo="$primary"
    curl -fsSL "$repo/gpg" -o /tmp/docker.gpg
  fi
  gpg --dearmor < /tmp/docker.gpg > /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg
  printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.gpg] %s %s stable\n' "$ARCH" "$repo" "$repo_codename" > /etc/apt/sources.list.d/docker.list
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker

  # Important: remove before writing. On some hosts this path may be a symlink to the real plugin.
  rm -f /usr/local/bin/docker-compose
  cat > /usr/local/bin/docker-compose <<'EOF_COMPOSE_WRAPPER'
#!/usr/bin/env sh
exec docker compose "$@"
EOF_COMPOSE_WRAPPER
  chmod 0755 /usr/local/bin/docker-compose

  if [ "$SERVER_PREP_CHINA" = "1" ]; then
    mkdir -p /etc/docker
    [ -f /etc/docker/daemon.json ] && cp -a /etc/docker/daemon.json "/etc/docker/daemon.json.bak.$(date +%Y%m%d_%H%M%S)"
    cat > /etc/docker/daemon.json <<'EOF_DOCKER_DAEMON'
{
  "registry-mirrors": [
    "https://docker.m.daocloud.io",
    "https://dockerproxy.com",
    "https://mirror.baidubce.com"
  ]
}
EOF_DOCKER_DAEMON
    systemctl restart docker
  fi
}

configure_ufw_docker() {
  [ "$SERVER_PREP_UFW_DOCKER" = "1" ] || return 0
  log "Configuring UFW for Docker bridge interfaces"
  ufw allow 22/tcp comment 'SSH' >/dev/null || true
  interfaces="$(ip -o link show | awk -F': ' '{print $2}' | sed 's/@.*//' | grep -E '^(docker[0-9]*|br-[0-9a-f]+)$' | sort -u || true)"
  for iface in $interfaces; do
    ufw allow in on "$iface" comment "allow docker bridge ingress $iface" >/dev/null || true
    ufw route allow in on "$iface" comment "allow docker bridge routed $iface" >/dev/null || true
    ufw route allow in on "$iface" out on any comment "allow docker bridge routed out $iface" >/dev/null || true
  done
  ufw --force enable >/dev/null
  ufw reload >/dev/null
  printf 'ufw_docker_interfaces=%s\n' "$interfaces"
}

validate_stack() {
  log "Validation"
  printf 'node='; bash -lc 'command -v node >/dev/null && node --version || true'
  printf 'npm='; bash -lc 'command -v npm >/dev/null && npm --version || true'
  printf 'codex='; bash -lc 'command -v codex >/dev/null && codex --version || true'
  printf 'claude='; bash -lc 'command -v claude >/dev/null && claude --version || true'
  printf 'pnpm='; bash -lc 'command -v pnpm >/dev/null && pnpm --version || true'
  printf 'uv='; command -v uv >/dev/null && uv --version || true
  if [ "$SERVER_PREP_OPENRESTY" = "1" ]; then
    printf 'openresty='; openresty -v 2>&1 || true
    printf 'openresty_service='; systemctl is-active openresty || true
    printf 'openresty_http='; curl -fsS http://127.0.0.1/ 2>/dev/null | tr -d '\n' || true; printf '\n'
    printf 'openresty_https='; curl -kfsS https://127.0.0.1/ 2>/dev/null | tr -d '\n' || true; printf '\n'
  fi
  if [ "$SERVER_PREP_CERTBOT" = "1" ]; then
    printf 'certbot='; command -v certbot >/dev/null && certbot --version || true
    snap list certbot certbot-dns-dnspod-10935336 certbot-dns-cloudflare 2>/dev/null || true
  fi
  if [ "$SERVER_PREP_CONNECTION_TUNING" = "1" ]; then
    printf 'nofile_soft='; ulimit -Sn || true
    printf 'nofile_hard='; ulimit -Hn || true
    printf 'sysctl_somaxconn='; sysctl -n net.core.somaxconn 2>/dev/null || true
    printf 'sysctl_tcp_max_syn_backlog='; sysctl -n net.ipv4.tcp_max_syn_backlog 2>/dev/null || true
    printf 'sshd_maxstartups='; sshd -T 2>/dev/null | awk '/^maxstartups / {print $2; exit}' || true
  fi
  if [ "$SERVER_PREP_MC" = "1" ]; then
    printf 'mc='; command -v mc >/dev/null && mc --version | head -n 1 || true
  fi
  if [ "$SERVER_PREP_DOCKER" = "1" ]; then
    printf 'docker='; docker --version || true
    printf 'compose='; docker compose version || true
    printf 'docker-compose='; docker-compose version || true
    printf 'docker_service='; systemctl is-active docker || true
    if [ "$SERVER_PREP_HELLO_WORLD" = "1" ]; then
      printf 'docker_hello_world\n'
      docker run --rm hello-world | sed -n '1,8p' || true
    fi
  fi
  ufw status verbose || true
}

as_root_check
detect_os
remove_china_mirrors_if_requested
configure_apt_mirrors_if_china
configure_package_source_environment
install_base_packages
configure_python_uv_sources
install_node_tools
install_openresty
install_certbot
install_docker
configure_connection_limits
install_minio_mc
configure_ufw_docker
validate_stack
'@

$remote = $remoteTemplate.
    Replace("__SERVER_PREP_CHINA__", $china).
    Replace("__SERVER_PREP_REMOVE_CHINA_MIRRORS__", $removeChinaMirrorsFlag).
    Replace("__SERVER_PREP_NODE__", $installNode).
    Replace("__SERVER_PREP_OPENRESTY__", $installOpenResty).
    Replace("__SERVER_PREP_CERTBOT__", $installCertbot).
    Replace("__SERVER_PREP_DOCKER__", $installDocker).
    Replace("__SERVER_PREP_UFW_DOCKER__", $configureUfwDocker).
    Replace("__SERVER_PREP_CONNECTION_TUNING__", $configureConnectionTuning).
    Replace("__SERVER_PREP_MC__", $installMc).
    Replace("__SERVER_PREP_HELLO_WORLD__", $runHelloWorld)

$remoteForStdin = $remote -replace "`r", ""
$remoteB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($remoteForStdin))
$sshArgs = @(
    "-o", "BatchMode=yes",
    "-o", "ServerAliveInterval=30",
    "-o", "ServerAliveCountMax=20",
    "-o", "ConnectTimeout=$ConnectTimeout",
    "-o", "StrictHostKeyChecking=accept-new",
    $target,
    "base64 -d -i | bash"
)

$remoteB64 | ssh @sshArgs
