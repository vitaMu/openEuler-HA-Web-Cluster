#!/usr/bin/env bash
set -euo pipefail
export LANG=en_US.UTF-8

ROLE="${1:?Usage: $0 lb01|lb02}"
if [ "$ROLE" = "lb01" ]; then
  NODE_IP="192.168.29.21"
else
  NODE_IP="192.168.29.22"
fi

echo "=== [1/4] Configuring PHP-FPM (unix socket, user/group nginx) ==="
cp -n /etc/php-fpm.d/www.conf /opt/backup/configs/php-fpm-www.conf.orig || true
sed -i 's/^user = .*/user = nginx/' /etc/php-fpm.d/www.conf
sed -i 's/^group = .*/group = nginx/' /etc/php-fpm.d/www.conf
sed -i 's/^listen.owner = .*/listen.owner = nginx/' /etc/php-fpm.d/www.conf
sed -i 's/^listen.group = .*/listen.group = nginx/' /etc/php-fpm.d/www.conf
sed -i 's/^;listen.owner = .*/listen.owner = nginx/' /etc/php-fpm.d/www.conf
sed -i 's/^;listen.group = .*/listen.group = nginx/' /etc/php-fpm.d/www.conf
sed -i 's/^listen.acl_users = .*/;listen.acl_users = apache,nginx/' /etc/php-fpm.d/www.conf
sed -i 's|^listen = .*|listen = /run/php-fpm/www.sock|' /etc/php-fpm.d/www.conf
mkdir -p /run/php-fpm
chown -R nginx:nginx /run/php-fpm /var/lib/php/session 2>/dev/null || true

echo "=== [2/4] Configuring Nginx main config (remove default :80 conflict) ==="
cp -n /etc/nginx/nginx.conf /opt/backup/configs/nginx.conf.orig || true
cat > /etc/nginx/nginx.conf <<'EOF'
user nginx;
worker_processes auto;
error_log /var/log/nginx/error.log notice;
pid /run/nginx.pid;

include /usr/share/nginx/modules/*.conf;

events {
    worker_connections 1024;
}

http {
    log_format  main  '$remote_addr - $remote_user [$time_local] "$request" '
                      '$status $body_bytes_sent "$http_referer" '
                      '"$http_user_agent" "$http_x_forwarded_for"';

    access_log  /var/log/nginx/access.log  main;

    sendfile            on;
    tcp_nopush          on;
    keepalive_timeout   65;
    types_hash_max_size 4096;

    include             /etc/nginx/mime.types;
    default_type        application/octet-stream;

    include /etc/nginx/conf.d/*.conf;
}
EOF

echo "=== [3/4] Writing /etc/nginx/conf.d/portal.conf bound strictly to $NODE_IP:80 & 127.0.0.1:80 ==="
cat > /etc/nginx/conf.d/portal.conf <<EOF
server {
    listen ${NODE_IP}:80;
    listen 127.0.0.1:80;
    server_name www.portal-g29.portal.edu.cn portal-lb01.lab.local portal-lb02.lab.local _;

    root /var/www/portal;
    index index.php info.php index.html;

    access_log /var/log/nginx/portal_access.log main;
    error_log  /var/log/nginx/portal_error.log warn;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }

    location ~ \.php\$ {
        try_files \$uri =404;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_pass unix:/run/php-fpm/www.sock;
    }
}
EOF

echo "=== [4/4] Setting /var/www/portal permissions & SELinux context ==="
mkdir -p /var/www/portal
chown -R ops:nginx /var/www/portal
chmod -R 755 /var/www/portal
restorecon -Rv /var/www/portal >/dev/null 2>&1 || true

nginx -t
systemctl enable --now php-fpm nginx
systemctl restart php-fpm nginx
echo "TASK_C_WEB_DONE:$ROLE"
