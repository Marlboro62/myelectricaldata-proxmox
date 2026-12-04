#!/usr/bin/env bash

# Copyright (c) 2026 Marlboro62
# Engine: community-scripts ORG (https://github.com/community-scripts/core)
# License: MIT | https://github.com/Marlboro62/myelectricaldata-proxmox/raw/main/LICENSE
# Source: https://github.com/MyElectricalData/myelectricaldata_new

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
$STD apt install -y nginx patch
msg_ok "Installed Dependencies"

PG_VERSION="17" setup_postgresql
PG_DB_NAME="myelectricaldata_client" PG_DB_USER="myelectricaldata" setup_postgresql_db
PYTHON_VERSION="3.11" setup_uv
NODE_VERSION="22" setup_nodejs

if [[ "${var_med_beta:-no}" == "yes" ]]; then
  # Bêta : version de MyElectricalData suivie par l'add-on « MyElectricalData New Beta », avec ses
  # correctifs (https://github.com/Marlboro62/hassio-addons, branche test-myelectricaldata-new)
  msg_info "Fetching MyElectricalData Beta"
  ADDON_RAW="https://raw.githubusercontent.com/Marlboro62/hassio-addons/test-myelectricaldata-new/myelectricaldata_new"
  MED_VERSION=$(curl -fsSL "$ADDON_RAW/Dockerfile" | sed -n 's/^ARG MED_VERSION=//p')
  MED_BETA=$(curl -fsSL "$ADDON_RAW/config.yaml" | sed -n 's/^version: "\(.*\)"/\1/p')
  mapfile -t MED_PATCHES < <(curl -fsSL "https://api.github.com/repos/Marlboro62/hassio-addons/contents/myelectricaldata_new/patches?ref=test-myelectricaldata-new" | grep '"name"' | cut -d'"' -f4 | grep '\.patch$' | sort)
  if [[ -z "$MED_VERSION" || -z "$MED_BETA" || ${#MED_PATCHES[@]} -eq 0 ]]; then
    msg_error "Beta version not found (GitHub unreachable?)"
    exit 1
  fi
  mkdir -p /opt/myelectricaldata
  curl -fsSL "https://codeload.github.com/MyElectricalData/myelectricaldata_new/tar.gz/refs/tags/$MED_VERSION" | tar -xz -C /opt/myelectricaldata --strip-components=1
  cd /opt/myelectricaldata
  for p in "${MED_PATCHES[@]}"; do
    if ! curl -fsSL "$ADDON_RAW/patches/$p" -o "/tmp/$p" || ! patch -p1 -N -s --no-backup-if-mismatch <"/tmp/$p" >/dev/null; then
      msg_error "Beta patch $p does not apply on MyElectricalData $MED_VERSION"
      exit 1
    fi
    rm -f "/tmp/$p"
  done
  echo "$MED_VERSION" >/root/.myelectricaldata
  echo "$MED_BETA" >/root/.myelectricaldata-beta
  msg_ok "Fetched MyElectricalData $MED_VERSION (beta $MED_BETA, ${#MED_PATCHES[@]} patches)"
else
  fetch_and_deploy_gh_release "myelectricaldata" "MyElectricalData/myelectricaldata_new" "tarball"
fi

msg_info "Configuring MyElectricalData Backend"
cat <<EOF >/opt/myelectricaldata/.env
MED_CLIENT_ID=${var_med_client_id}
MED_CLIENT_SECRET=${var_med_client_secret}
MED_API_URL=https://www.v2.myelectricaldata.fr/api
DATABASE_URL=postgresql+asyncpg://${PG_DB_USER}:${PG_DB_PASS}@127.0.0.1:5432/${PG_DB_NAME}
VICTORIAMETRICS_URL=
SECRET_KEY=$(random_password 43)
ALGORITHM=HS256
ACCESS_TOKEN_EXPIRE_MINUTES=43200
ALLOWED_HOSTS=
TZ=Europe/Paris
DEBUG=false
API_HOST=127.0.0.1
API_PORT=8000
PYTHONUNBUFFERED=1
EOF
chmod 600 /opt/myelectricaldata/.env
cd /opt/myelectricaldata/apps/api
# uv.lock amont parfois en retard sur pyproject.toml (2.20.0) : sinon, résolution sans verrou
$STD uv sync --locked --no-dev --no-install-project || $STD uv sync --no-dev --no-install-project
msg_ok "Configured MyElectricalData Backend"

msg_info "Applying Local Patches"
cat <<'EOF' >/usr/local/bin/myelectricaldata-patches
#!/usr/bin/env bash
# Applies the local UI patches (e.g. "Passerelle" menu link) to the upstream sources
REPO=https://raw.githubusercontent.com/Marlboro62/myelectricaldata-proxmox/main/patches
cd /opt/myelectricaldata || exit 0
for p in lien-passerelle.patch; do
  if curl -fsSL "$REPO/$p" -o "/tmp/$p"; then
    if patch -p1 -N --dry-run -s <"/tmp/$p" >/dev/null 2>&1; then
      patch -p1 -N -s <"/tmp/$p" && echo "Applied $p"
    else
      echo "Skipped $p (already applied or not compatible with this version)"
    fi
    rm -f "/tmp/$p"
  fi
done
EOF
chmod +x /usr/local/bin/myelectricaldata-patches
$STD /usr/local/bin/myelectricaldata-patches
msg_ok "Applied Local Patches"

msg_info "Installing import-v1 Command"
curl -fsSL https://raw.githubusercontent.com/Marlboro62/myelectricaldata-proxmox/main/tools/import-v1 -o /usr/local/bin/import-v1
chmod +x /usr/local/bin/import-v1
msg_ok "Installed import-v1 Command"

msg_info "Installing myelectricaldata-beta Command"
curl -fsSL https://raw.githubusercontent.com/Marlboro62/myelectricaldata-proxmox/main/tools/myelectricaldata-beta -o /usr/local/bin/myelectricaldata-beta
chmod +x /usr/local/bin/myelectricaldata-beta
msg_ok "Installed myelectricaldata-beta Command"

msg_info "Building MyElectricalData Frontend"
cd /opt/myelectricaldata/apps/web
export VITE_API_BASE_URL=/api
$STD npm ci
$STD npm run build
msg_ok "Built MyElectricalData Frontend"

msg_info "Setting up Version Badge"
mkdir -p /usr/local/share/myelectricaldata
curl -fsSL https://raw.githubusercontent.com/Marlboro62/myelectricaldata-proxmox/main/tools/badge.js -o /usr/local/share/myelectricaldata/badge.js
cat /usr/local/share/myelectricaldata/badge.js >>/opt/myelectricaldata/apps/web/dist/env.js
curl -fsSL https://raw.githubusercontent.com/Marlboro62/myelectricaldata-proxmox/main/tools/myelectricaldata-version -o /usr/local/bin/myelectricaldata-version
chmod +x /usr/local/bin/myelectricaldata-version
cat <<'EOF' >/etc/systemd/system/myelectricaldata-version.service
[Unit]
Description=MyElectricalData version check for the web UI badge
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/myelectricaldata-version
EOF
cat <<'EOF' >/etc/systemd/system/myelectricaldata-version.timer
[Unit]
Description=MyElectricalData version check every 15 minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=15min

[Install]
WantedBy=timers.target
EOF
systemctl enable -q --now myelectricaldata-version.timer
/usr/local/bin/myelectricaldata-version || true
msg_ok "Set up Version Badge"

msg_info "Configuring Nginx"
cat <<'EOF' >/etc/nginx/sites-available/myelectricaldata
server {
    listen 8100;
    server_name _;

    root /opt/myelectricaldata/apps/web/dist;
    index index.html;

    location /api/ {
        proxy_pass http://127.0.0.1:8000/;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 300s;
    }

    # Always revalidate the entry files so a new version is picked up after an update
    location = /index.html {
        add_header Cache-Control "no-cache";
    }
    location = /env.js {
        add_header Cache-Control "no-cache";
    }
    location = /lxc-version.json {
        add_header Cache-Control "no-cache";
    }

    # Build assets have a content hash in their name: cache them for a long time
    location /assets/ {
        add_header Cache-Control "public, max-age=31536000, immutable";
    }

    location / {
        try_files $uri $uri/ /index.html;
    }
}
EOF
nginx_enable_site "myelectricaldata"
msg_ok "Configured Nginx"

msg_info "Creating MyElectricalData Service"
cat <<EOF >/etc/systemd/system/myelectricaldata.service
[Unit]
Description=MyElectricalData Backend
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=/opt/myelectricaldata/apps/api
EnvironmentFile=/opt/myelectricaldata/.env
ExecStartPre=/opt/myelectricaldata/apps/api/.venv/bin/alembic upgrade head
ExecStart=/opt/myelectricaldata/apps/api/.venv/bin/uvicorn src.main:app --host 127.0.0.1 --port 8000
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl enable -q --now myelectricaldata
msg_ok "Created MyElectricalData Service"

msg_info "Adding Version Info to Login Banner"
cat <<'EOF' >/etc/profile.d/99-myelectricaldata.sh
if [[ -f /root/.myelectricaldata ]]; then
  _med_cur=$(cat /root/.myelectricaldata)
  _med_new=$(curl -fsSL --max-time 3 https://api.github.com/repos/MyElectricalData/myelectricaldata_new/releases/latest 2>/dev/null | grep -m1 '"tag_name"' | cut -d'"' -f4)
  echo -e "    📦 MyElectricalData : ${_med_cur#v}"
  if [[ -f /root/.myelectricaldata-beta ]]; then
    echo -e "    🧪 Bêta $(cat /root/.myelectricaldata-beta) (mise à jour : update ; version stable : myelectricaldata-beta off)"
  elif [[ -n "$_med_new" && "${_med_new#v}" != "${_med_cur#v}" ]]; then
    echo -e "    ⬆️  Mise à jour disponible : ${_med_new#v} (tapez : update)"
  else
    echo -e "    ✅ MyElectricalData est à jour"
  fi
  echo
  unset _med_cur _med_new
fi
EOF
msg_ok "Added Version Info to Login Banner"

motd_ssh
customize
cleanup_lxc
