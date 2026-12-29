<?php
header('Content-Type: text/plain; charset=utf-8');
$hostname = gethostname();
$server_addr = $_SERVER['SERVER_ADDR'] ?? 'unknown';
$remote_addr = $_SERVER['REMOTE_ADDR'] ?? 'unknown';
$forwarded_for = $_SERVER['HTTP_X_FORWARDED_FOR'] ?? 'direct';
$php_ver = PHP_VERSION;
$now = date('Y-m-d H:i:s T');

echo "=== Portal Cluster Dynamic Node Info ===\n";
echo "timestamp    : {$now}\n";
echo "hostname     : {$hostname}\n";
echo "SERVER_ADDR  : {$server_addr}\n";
echo "REMOTE_ADDR  : {$remote_addr}\n";
echo "X_FORWARDED  : {$forwarded_for}\n";
echo "PHP_VERSION  : {$php_ver}\n";

$db_host = '192.168.29.41';
$db_user = 'portal_app';
$db_pass = '<MYSQL_APP_PASSWORD>';
$db_name = 'portal_db';

mysqli_report(MYSQLI_REPORT_OFF);
$conn = mysqli_init();
$conn->options(MYSQLI_OPT_CONNECT_TIMEOUT, 1);
$ok = @$conn->real_connect($db_host, $db_user, $db_pass, $db_name, 3306);
if ($ok && !$conn->connect_errno) {
    $conn->set_charset('utf8mb4');
    $res = $conn->query("SELECT id, code, title, department, published_at FROM notices ORDER BY id ASC LIMIT 1");
    $cnt_res = $conn->query("SELECT COUNT(*) AS cnt FROM notices");
    $cnt = ($cnt_res && ($r = $cnt_res->fetch_assoc())) ? $r['cnt'] : '0';
    echo "DB_STATUS    : CONNECTED ({$db_host}:3306/{$db_name})\n";
    echo "DB_ROWS      : {$cnt}\n";
    if ($res && ($row = $res->fetch_assoc())) {
        echo "DB_SAMPLE    : [{$row['code']}] {$row['title']} ({$row['department']}, {$row['published_at']})\n";
    }
    $conn->close();
} else {
    $err = $conn ? $conn->connect_error : 'mysqli_init_failed';
    echo "DB_STATUS    : DISCONNECTED ({$err})\n";
}
