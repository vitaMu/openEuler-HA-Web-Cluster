#!/usr/bin/env bash
set -euo pipefail
export LANG=en_US.UTF-8

echo "=== [1/5] Stopping and removing old MariaDB / httpd on VM1 ==="
systemctl disable --now mariadb httpd 2>/dev/null || true
dnf remove -y mariadb-server mariadb mariadb-common mariadb-config mariadb-connector-c httpd 2>/dev/null || true

echo "=== [2/5] Installing createrepo_c and dnf-plugins-core ==="
dnf install -y createrepo_c dnf-plugins-core

echo "=== [3/5] Downloading full offline RPM repository to /opt/local-repo ==="
mkdir -p /opt/local-repo
dnf download --resolve --alldeps --destdir=/opt/local-repo \
  bind bind-utils nginx php php-fpm php-mysqlnd \
  mysql mysql-server haproxy keepalived rsync \
  httpd-tools openssl chrony firewalld \
  policycoreutils-python-utils iputils vim-enhanced curl tar tree createrepo_c

echo "=== [4/5] Building repository metadata ==="
createrepo_c /opt/local-repo
echo "RPM count: $(ls -1 /opt/local-repo/*.rpm | wc -l)"
du -sh /opt/local-repo

echo "=== [5/5] Archiving local-repo for distribution ==="
tar -cf /tmp/local-repo.tar -C /opt local-repo
ls -lh /tmp/local-repo.tar
echo "BUILD_REPO_DONE"
