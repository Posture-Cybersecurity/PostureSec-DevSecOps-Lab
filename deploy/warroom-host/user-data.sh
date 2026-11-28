#!/bin/bash
# ============================================
# PostureSec War Room host bootstrap (cloud-init user-data)
# Installs Docker + the Compose plugin on Ubuntu 22.04.
# If app_repo_url is set, clones it and brings up the hosted Compose stack.
#
# Note: the repo's deploy/setup.sh is a Node/PostgreSQL/Nginx/PM2 bootstrap
# and is not reused here — this host runs the Dockerized hosted Compose stack.
# ============================================
set -euxo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y ca-certificates curl git gnupg

# --- Docker Engine + Compose plugin (official repo) ---
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg

. /etc/os-release
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable" \
  > /etc/apt/sources.list.d/docker.list

apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker
usermod -aG docker ubuntu || true

# --- Optionally deploy the hosted Compose stack ---
APP_REPO_URL="${app_repo_url}"
APP_COMPOSE_FILE="${app_compose_file}"
if [ -n "$APP_REPO_URL" ]; then
  git clone "$APP_REPO_URL" /opt/posturesec
  cd /opt/posturesec
  docker compose -f "$APP_COMPOSE_FILE" up -d --build
fi
