#!/usr/bin/env bash
set -euo pipefail
export LANG=en_US.UTF-8

ROLE="${1:?Usage: $0 lb01|lb02|db01}"

echo "=== [1/5] Configuring Firewalld for $ROLE ==="
systemctl enable --now firewalld
firewall-cmd --set-default-zone=public >/dev/null 2>&1 || true

case "$ROLE" in
  lb01|lb02)
    firewall-cmd --permanent --add-service=ssh
    firewall-cmd --permanent --add-port=80/tcp
    firewall-cmd --permanent --add-port=443/tcp
    firewall-cmd --permanent --add-rich-rule='rule protocol value="vrrp" accept'
    ;;
  db01)
    firewall-cmd --permanent --add-service=ssh
    firewall-cmd --permanent --add-port=53/tcp
    firewall-cmd --permanent --add-port=53/udp
    firewall-cmd --permanent --add-port=123/udp
    firewall-cmd --permanent --add-rich-rule='rule family="ipv4" source address="192.168.29.21/32" port port="3306" protocol="tcp" accept'
    firewall-cmd --permanent --add-rich-rule='rule family="ipv4" source address="192.168.29.22/32" port port="3306" protocol="tcp" accept'
    firewall-cmd --permanent --add-rich-rule='rule family="ipv4" source address="192.168.29.1/32" port port="3306" protocol="tcp" accept'
    ;;
esac
firewall-cmd --reload

echo "=== [2/5] Configuring Chronyd internal time sync ==="
cp -n /etc/chrony.conf /opt/backup/configs/chrony.conf.orig || true
if [ "$ROLE" = "db01" ]; then
  cat > /etc/chrony.conf <<'EOF'
driftfile /var/lib/chrony/drift
makestep 1.0 3
rtcsync
allow 192.168.29.0/24
local stratum 10
logdir /var/log/chrony
EOF
else
  cat > /etc/chrony.conf <<'EOF'
server 192.168.29.41 iburst
driftfile /var/lib/chrony/drift
makestep 1.0 3
rtcsync
logdir /var/log/chrony
EOF
fi
systemctl enable --now chronyd
systemctl restart chronyd

echo "=== [3/5] Configuring SELinux booleans (if enforcing/permissive) ==="
if [ "$(getenforce)" != "Disabled" ]; then
  if [ "$ROLE" = "lb01" ] || [ "$ROLE" = "lb02" ]; then
    setsebool -P httpd_can_network_connect 1
    setsebool -P httpd_can_network_connect_db 1
    setsebool -P haproxy_connect_any 1
  fi
fi

echo "=== [4/5] Hardening SSHD (Disable root remote login) ==="
cp -n /etc/ssh/sshd_config /opt/backup/configs/sshd_config.orig || true
if grep -qE '^#?PermitRootLogin' /etc/ssh/sshd_config; then
  sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config
else
  echo 'PermitRootLogin no' >> /etc/ssh/sshd_config
fi
rm -f /etc/ssh/sshd_config.d/*root* 2>/dev/null || true
sshd -t
systemctl reload sshd

echo "=== [5/5] Kernel tuning for HAProxy non-local VIP bind (lb01/lb02) ==="
if [ "$ROLE" = "lb01" ] || [ "$ROLE" = "lb02" ]; then
  cat > /etc/sysctl.d/99-haproxy.conf <<'EOF'
net.ipv4.ip_nonlocal_bind = 1
EOF
  sysctl --system >/dev/null
fi

echo "TASK_A_BASELINE_DONE:$ROLE"
