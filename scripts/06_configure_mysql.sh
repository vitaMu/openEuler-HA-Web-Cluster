#!/usr/bin/env bash
set -euo pipefail
export LANG=en_US.UTF-8

echo "=== [1/4] Configuring /etc/my.cnf for MySQL 8.0 (memory tuned + bind) ==="
cp -n /etc/my.cnf /opt/backup/configs/my.cnf.orig || true
cat > /etc/my.cnf <<'EOF'
[mysqld]
datadir=/var/lib/mysql
socket=/var/lib/mysql/mysql.sock
log-error=/var/log/mysql/mysqld.log
pid-file=/run/mysqld/mysqld.pid
bind-address=0.0.0.0
port=3306
innodb_buffer_pool_size=128M
max_connections=300
character-set-server=utf8mb4
collation-server=utf8mb4_unicode_ci
default_authentication_plugin=mysql_native_password

[client]
socket=/var/lib/mysql/mysql.sock
EOF

mkdir -p /var/log/mysql /run/mysqld
chown -R mysql:mysql /var/log/mysql /run/mysqld /var/lib/mysql

echo "=== [2/4] Starting MySQL 8.0 service ==="
systemctl enable --now mysqld
sleep 2

echo "=== [3/4] Securing MySQL 8.0 root account & removing anonymous/test ==="
ROOT_PW='<MYSQL_ROOT_PASSWORD>'
if mysql -u root --connect-expired-password -e "SELECT 1;" >/dev/null 2>&1; then
  mysql -u root --connect-expired-password <<SQL
ALTER USER 'root'@'localhost' IDENTIFIED BY '${ROOT_PW}';
DELETE FROM mysql.user WHERE User='';
DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';
FLUSH PRIVILEGES;
SQL
elif mysql -u root -p"${ROOT_PW}" -e "SELECT 1;" >/dev/null 2>&1; then
  echo "Root password already configured."
else
  TMP_PW=$(grep 'temporary password' /var/log/mysql/mysqld.log /var/log/mysqld.log 2>/dev/null | awk '{print $NF}' | tail -n1 || true)
  if [ -n "$TMP_PW" ]; then
    mysql -u root -p"${TMP_PW}" --connect-expired-password <<SQL
ALTER USER 'root'@'localhost' IDENTIFIED BY '${ROOT_PW}';
DELETE FROM mysql.user WHERE User='';
DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';
FLUSH PRIVILEGES;
SQL
  else
    echo "ERROR: Cannot determine initial root auth method" >&2
    exit 1
  fi
fi

echo "=== [4/4] Creating business database, table, seed data, and least-privilege users ==="
mysql -u root -p"${ROOT_PW}" <<'SQL'
CREATE DATABASE IF NOT EXISTS portal_db DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE portal_db;

CREATE TABLE IF NOT EXISTS notices (
    id INT AUTO_INCREMENT PRIMARY KEY,
    code VARCHAR(32) NOT NULL UNIQUE,
    title VARCHAR(128) NOT NULL,
    department VARCHAR(64) NOT NULL,
    published_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

INSERT IGNORE INTO notices (id, code, title, department, published_at) VALUES
(1, 'ADM-2026-001', '2026 Undergraduate Admissions Portal High-Availability Launch', 'Admissions Office', '2026-12-01 09:00:00'),
(2, 'ACA-2026-002', 'Final Examination Schedule for Fall Semester 2026', 'Academic Affairs', '2026-12-05 14:30:00'),
(3, 'ICT-2026-003', 'openEuler Enterprise Web Cluster Maintenance Notice', 'ICT School Ops', '2026-12-08 10:15:00'),
(4, 'LAB-2026-004', 'Cloud Infrastructure Lab Reservation Guidelines', 'Lab Center', '2026-12-09 16:00:00'),
(5, 'SYS-2026-005', 'Keepalived VRRP and HAProxy Failover Drill Announcement', 'Network Center', '2026-12-10 08:45:00');

CREATE USER IF NOT EXISTS 'portal_app'@'192.168.29.%' IDENTIFIED WITH mysql_native_password BY '<MYSQL_APP_PASSWORD>';
ALTER USER 'portal_app'@'192.168.29.%' IDENTIFIED WITH mysql_native_password BY '<MYSQL_APP_PASSWORD>';
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'portal_app'@'192.168.29.%';
GRANT SELECT, INSERT, UPDATE ON portal_db.* TO 'portal_app'@'192.168.29.%';

CREATE USER IF NOT EXISTS 'portal_bak'@'localhost' IDENTIFIED WITH mysql_native_password BY '<MYSQL_BAK_PASSWORD>';
ALTER USER 'portal_bak'@'localhost' IDENTIFIED WITH mysql_native_password BY '<MYSQL_BAK_PASSWORD>';
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'portal_bak'@'localhost';
GRANT SELECT, LOCK TABLES, SHOW VIEW, TRIGGER ON portal_db.* TO 'portal_bak'@'localhost';
GRANT PROCESS ON *.* TO 'portal_bak'@'localhost';

FLUSH PRIVILEGES;
SHOW GRANTS FOR 'portal_app'@'192.168.29.%';
SHOW GRANTS FOR 'portal_bak'@'localhost';
SELECT id, code, title FROM portal_db.notices;
SQL

echo "TASK_D_MYSQL_DONE"
