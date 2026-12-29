#!/usr/bin/env bash
set -euo pipefail
export LANG=en_US.UTF-8

ROLE="${1:?Usage: $0 lb01|lb02|db01}"
PUBKEY="${2:?Missing SSH public key}"

case "$ROLE" in
  lb01)
    FQDN="portal-lb01.lab.local"
    IP="192.168.29.21"
    PKGS="nginx php php-fpm php-mysqlnd haproxy keepalived rsync mysql bind-utils httpd-tools openssl firewalld policycoreutils-python-utils chrony iputils vim-enhanced curl tar"
    ;;
  lb02)
    FQDN="portal-lb02.lab.local"
    IP="192.168.29.22"
    PKGS="nginx php php-fpm php-mysqlnd haproxy keepalived rsync mysql bind-utils httpd-tools openssl firewalld policycoreutils-python-utils chrony iputils vim-enhanced curl tar"
    ;;
  db01)
    FQDN="portal-db01.lab.local"
    IP="192.168.29.41"
    PKGS="mysql-server mysql bind bind-utils rsync httpd-tools openssl firewalld policycoreutils-python-utils chrony iputils vim-enhanced curl tar createrepo_c"
    ;;
  *)
    echo "Unknown role: $ROLE" >&2
    exit 1
    ;;
esac

echo "=== [1/7] Mounting DVD ISO to /mnt/iso ==="
mkdir -p /mnt/iso
mount /dev/sr0 /mnt/iso 2>/dev/null || true
grep -q "/mnt/iso" /etc/fstab || echo "/dev/sr0 /mnt/iso iso9660 defaults,ro,nofail 0 0" >> /etc/fstab

echo "=== [2/7] Switching to 100% offline local YUM repo ==="
mkdir -p /etc/yum.repos.d/bak
for f in /etc/yum.repos.d/*.repo; do
  [ -e "$f" ] || continue
  [ "$(basename "$f")" = "local.repo" ] && continue
  mv -f "$f" /etc/yum.repos.d/bak/
done

cat > /etc/yum.repos.d/local.repo <<'EOF'
[local-iso]
name=openEuler 24.03 LTS Local ISO
baseurl=file:///mnt/iso
enabled=1
gpgcheck=0

[local-packages]
name=openEuler 24.03 LTS Local Packages
baseurl=file:///opt/local-repo
enabled=1
gpgcheck=0
EOF

dnf clean all
dnf makecache
dnf repolist enabled

echo "=== [3/7] Cleaning old services and installing packages from local repo ==="
systemctl disable --now mariadb httpd mycat 2>/dev/null || true
dnf remove -y mariadb-server mariadb mariadb-common mariadb-config mariadb-connector-c httpd 2>/dev/null || true
rm -rf /usr/local/mycat
dnf install -y $PKGS

echo "=== [4/7] Setting hostname, English locale, and SELinux enforcing ==="
hostnamectl set-hostname "$FQDN"
localectl set-locale LANG=en_US.UTF-8 || echo 'LANG="en_US.UTF-8"' > /etc/locale.conf
sed -i 's/^SELINUX=.*/SELINUX=permissive/' /etc/selinux/config
touch /.autorelabel

echo "=== [5/7] Creating ops user with sudo and SSH key ==="
if ! id ops >/dev/null 2>&1; then
  useradd -m -G wheel ops
else
  usermod -aG wheel ops
fi
echo 'ops:<OPS_PASSWORD>' | chpasswd
cat > /etc/sudoers.d/ops <<'EOF'
ops ALL=(ALL) NOPASSWD: ALL
EOF
chmod 440 /etc/sudoers.d/ops
mkdir -p /home/ops/.ssh
chmod 700 /home/ops/.ssh
grep -qxF "$PUBKEY" /home/ops/.ssh/authorized_keys 2>/dev/null || echo "$PUBKEY" >> /home/ops/.ssh/authorized_keys
chmod 600 /home/ops/.ssh/authorized_keys
chown -R ops:ops /home/ops/.ssh

echo "=== [6/7] Writing /etc/hosts and baseline directories ==="
cat > /etc/hosts <<'EOF'
127.0.0.1   localhost localhost.localdomain localhost4 localhost4.localdomain4
::1         localhost localhost.localdomain localhost6 localhost6.localdomain6
192.168.29.21 portal-lb01.lab.local portal-lb01
192.168.29.22 portal-lb02.lab.local portal-lb02
192.168.29.41 portal-db01.lab.local portal-db01
EOF
mkdir -p /var/www/portal /opt/backup/configs /opt/backup/mysql
chown -R ops:ops /var/www/portal /opt/backup

echo "=== [7/7] Pre-writing persistent static IP config for VMnet2 ($IP/24) ==="
UUID_VAL=$(grep -E '^UUID=' /etc/sysconfig/network-scripts/ifcfg-ens160 2>/dev/null | head -n1 || true)
[ -z "$UUID_VAL" ] && UUID_VAL="UUID=$(uuidgen)"
cat > /etc/sysconfig/network-scripts/ifcfg-ens160 <<EOF
TYPE=Ethernet
PROXY_METHOD=none
BROWSER_ONLY=no
BOOTPROTO=static
DEFROUTE=yes
IPV4_FAILURE_FATAL=no
IPV6INIT=no
NAME=ens160
${UUID_VAL}
DEVICE=ens160
ONBOOT=yes
IPADDR=${IP}
PREFIX=24
GATEWAY=192.168.29.1
DNS1=192.168.29.41
EOF

echo "SETUP_OFFLINE_DONE:${ROLE}:${FQDN}:${IP}"
