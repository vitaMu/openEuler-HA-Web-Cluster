#!/usr/bin/env bash
set -euo pipefail
export LANG=en_US.UTF-8

ROLE="${1:?Usage: $0 lb01|lb02}"
if [ "$ROLE" = "lb01" ]; then
  ROUTER_ID="portal-lb01"
  PRIO="100"
else
  ROUTER_ID="portal-lb02"
  PRIO="90"
fi

echo "=== [1/3] Configuring HAProxy (bind VIP 192.168.29.100:80, roundrobin + health checks) ==="
cp -n /etc/haproxy/haproxy.cfg /opt/backup/configs/haproxy.cfg.orig || true
cat > /etc/haproxy/haproxy.cfg <<'EOF'
global
    log         127.0.0.1 local2
    chroot      /var/lib/haproxy
    pidfile     /var/run/haproxy.pid
    maxconn     4000
    user        haproxy
    group       haproxy
    daemon
    stats socket /var/lib/haproxy/stats

defaults
    mode                    http
    log                     global
    option                  httplog
    option                  dontlognull
    option                  http-server-close
    option forwardfor       except 127.0.0.0/8
    option                  redispatch
    retries                 3
    timeout http-request    10s
    timeout queue           1m
    timeout connect         3s
    timeout client          30s
    timeout server          30s
    timeout http-keep-alive 10s
    timeout check           3s
    maxconn                 3000

frontend portal_http_front
    bind 192.168.29.100:80
    default_backend portal_web_back

backend portal_web_back
    balance roundrobin
    option httpchk
    http-check send meth GET uri /healthz.php ver HTTP/1.1 hdr Host www.portal-g29.portal.edu.cn
    http-check expect status 200
    server portal-lb01 192.168.29.21:80 check inter 2000ms fall 2 rise 2
    server portal-lb02 192.168.29.22:80 check inter 2000ms fall 2 rise 2
EOF

haproxy -c -f /etc/haproxy/haproxy.cfg
systemctl enable --now haproxy
systemctl restart haproxy

echo "=== [2/3] Configuring Keepalived health check script ==="
cat > /etc/keepalived/chk_haproxy.sh <<'EOF'
#!/usr/bin/env bash
if ! pgrep -x haproxy >/dev/null 2>&1; then
    exit 1
fi
exit 0
EOF
chmod +x /etc/keepalived/chk_haproxy.sh
restorecon -Rv /etc/keepalived >/dev/null 2>&1 || true

echo "=== [3/3] Configuring Keepalived VRRP (VIP 192.168.29.100/24, nopreempt) ==="
cp -n /etc/keepalived/keepalived.conf /opt/backup/configs/keepalived.conf.orig || true
cat > /etc/keepalived/keepalived.conf <<EOF
global_defs {
    router_id ${ROUTER_ID}
    script_user root
    enable_script_security
}

vrrp_script chk_haproxy {
    script "/etc/keepalived/chk_haproxy.sh"
    interval 2
    weight -20
    fall 2
    rise 2
}

vrrp_instance VI_PORTAL {
    state BACKUP
    interface ens160
    virtual_router_id 51
    priority ${PRIO}
    advert_int 1
    nopreempt
    authentication {
        auth_type PASS
        auth_pass <VRRP_AUTH_PASS>
    }
    virtual_ipaddress {
        192.168.29.100/24 dev ens160 label ens160:vip
    }
    track_script {
        chk_haproxy
    }
}
EOF

keepalived -t -f /etc/keepalived/keepalived.conf
systemctl enable --now keepalived
systemctl restart keepalived
echo "TASK_E_LB_HA_DONE:$ROLE"
