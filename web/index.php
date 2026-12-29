<?php
$hostname = gethostname();
$server_addr = $_SERVER['SERVER_ADDR'] ?? 'unknown';
$remote_addr = $_SERVER['REMOTE_ADDR'] ?? 'unknown';
$php_ver = PHP_VERSION;
$now = date('Y-m-d H:i:s T');

mysqli_report(MYSQLI_REPORT_OFF);
$conn = mysqli_init();
$conn->options(MYSQLI_OPT_CONNECT_TIMEOUT, 1);
$ok = @$conn->real_connect('192.168.29.41', 'portal_app', '<MYSQL_APP_PASSWORD>', 'portal_db', 3306);
$rows = [];
$db_status = 'DISCONNECTED';
if ($ok && !$conn->connect_errno) {
    $conn->set_charset('utf8mb4');
    $db_status = 'CONNECTED (192.168.29.41:3306/portal_db)';
    $res = $conn->query("SELECT id, code, title, department, published_at FROM notices ORDER BY id ASC");
    if ($res) {
        while ($r = $res->fetch_assoc()) {
            $rows[] = $r;
        }
    }
    $conn->close();
}
?><!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>College Portal Cluster - portal-g29</title>
<style>
body { font-family: Arial, sans-serif; margin: 32px; background: #f5f7fa; color: #222; }
.card { background: #fff; padding: 20px; border-radius: 8px; box-shadow: 0 2px 6px rgba(0,0,0,0.08); max-width: 820px; margin-bottom: 20px; }
table { width: 100%; border-collapse: collapse; margin-top: 12px; }
th, td { border: 1px solid #ddd; padding: 8px 10px; text-align: left; }
th { background: #eef2f7; }
code { background: #f0f2f5; padding: 2px 6px; border-radius: 4px; }
</style>
</head>
<body>
<div class="card">
  <h2>College Portal HA Web Cluster (www.portal-g29.portal.edu.cn)</h2>
  <p><strong>Backend Hostname:</strong> <code><?= htmlspecialchars($hostname) ?></code> |
     <strong>SERVER_ADDR:</strong> <code><?= htmlspecialchars($server_addr) ?></code> |
     <strong>REMOTE_ADDR:</strong> <code><?= htmlspecialchars($remote_addr) ?></code> |
     <strong>PHP:</strong> <code><?= htmlspecialchars($php_ver) ?></code></p>
  <p><strong>Database Status:</strong> <code><?= htmlspecialchars($db_status) ?></code> |
     <strong>Server Time:</strong> <code><?= htmlspecialchars($now) ?></code></p>
</div>
<div class="card">
  <h3>Portal Notices (MySQL 8.0 Live Query)</h3>
  <table>
    <tr><th>ID</th><th>Code</th><th>Title</th><th>Department</th><th>Published</th></tr>
    <?php foreach ($rows as $r): ?>
    <tr>
      <td><?= htmlspecialchars($r['id']) ?></td>
      <td><?= htmlspecialchars($r['code']) ?></td>
      <td><?= htmlspecialchars($r['title']) ?></td>
      <td><?= htmlspecialchars($r['department']) ?></td>
      <td><?= htmlspecialchars($r['published_at']) ?></td>
    </tr>
    <?php endforeach; ?>
  </table>
</div>
</body>
</html>
