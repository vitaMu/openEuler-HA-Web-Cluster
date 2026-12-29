#!/usr/bin/env bash
set -euo pipefail
export LANG=en_US.UTF-8

cp -n /etc/named.conf /opt/backup/configs/named.conf.orig || true

cat > /etc/named.conf <<'EOF'
options {
    listen-on port 53 { 127.0.0.1; 192.168.29.41; };
    listen-on-v6 port 53 { none; };
    directory       "/var/named";
    dump-file       "/var/named/data/cache_dump.db";
    statistics-file "/var/named/data/named_stats.txt";
    memstatistics-file "/var/named/data/named_mem_stats.txt";
    secroots-file   "/var/named/data/named.secroots";
    recursing-file  "/var/named/data/named.recursing";
    allow-query     { localhost; 192.168.29.0/24; };
    recursion no;
    dnssec-validation no;
    managed-keys-directory "/var/named/dynamic";
    pid-file "/run/named/named.pid";
    session-keyfile "/run/named/session.key";
};

logging {
    channel default_debug {
        file "data/named.run";
        severity dynamic;
    };
};

zone "." IN {
    type hint;
    file "named.ca";
};

zone "portal.edu.cn" IN {
    type master;
    file "/var/named/portal.edu.cn.zone";
    allow-update { none; };
};

zone "lab.local" IN {
    type master;
    file "/var/named/lab.local.zone";
    allow-update { none; };
};

zone "29.168.192.in-addr.arpa" IN {
    type master;
    file "/var/named/29.168.192.rev";
    allow-update { none; };
};

include "/etc/named.rfc1912.zones";
include "/etc/named.root.key";
EOF

cat > /var/named/portal.edu.cn.zone <<'EOF'
$TTL 300
@   IN  SOA portal-db01.lab.local. admin.portal.edu.cn. (
            2026121101  ; serial
            3600        ; refresh
            900         ; retry
            604800      ; expire
            300 )       ; minimum
    IN  NS  portal-db01.lab.local.
www.portal-g29  IN  A   192.168.29.100
EOF

cat > /var/named/lab.local.zone <<'EOF'
$TTL 300
@   IN  SOA portal-db01.lab.local. admin.lab.local. (
            2026121101
            3600
            900
            604800
            300 )
    IN  NS  portal-db01.lab.local.
portal-db01 IN  A   192.168.29.41
portal-lb01 IN  A   192.168.29.21
portal-lb02 IN  A   192.168.29.22
EOF

cat > /var/named/29.168.192.rev <<'EOF'
$TTL 300
@   IN  SOA portal-db01.lab.local. admin.portal.edu.cn. (
            2026121101
            3600
            900
            604800
            300 )
    IN  NS  portal-db01.lab.local.
21  IN  PTR portal-lb01.lab.local.
22  IN  PTR portal-lb02.lab.local.
41  IN  PTR portal-db01.lab.local.
100 IN  PTR www.portal-g29.portal.edu.cn.
EOF

chown root:named /etc/named.conf /var/named/portal.edu.cn.zone /var/named/lab.local.zone /var/named/29.168.192.rev
chmod 640 /etc/named.conf /var/named/portal.edu.cn.zone /var/named/lab.local.zone /var/named/29.168.192.rev
restorecon -Rv /etc/named.conf /var/named >/dev/null 2>&1 || true

named-checkconf /etc/named.conf
named-checkzone portal.edu.cn /var/named/portal.edu.cn.zone
named-checkzone lab.local /var/named/lab.local.zone
named-checkzone 29.168.192.in-addr.arpa /var/named/29.168.192.rev

systemctl enable --now named
systemctl reload named
echo "TASK_B_DNS_DONE"
