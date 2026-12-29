# 《openEuler企业级应用》期末大作业实操报告

**题目**：openEuler企业级Web集群一体化部署与高可用验证  
**依据**：《Q01 · 期末大作业任务书（下发版v1.1，2026-11-20）》

| 项目 | 内容 |
| :--- | :--- |
| **作者** | vitaMu |
| **组名（域名前缀）** | `portal-g29`（站点域名：`www.portal-g29.portal.edu.cn`） |
| **节点数量** | 合并3台（双合并方案，LB主备与Web×2均物理跨节点分布，见表1-1） |
| **网段与VIP** | `192.168.29.0/24`（网关`192.168.29.1`）/ VIP `192.168.29.100` |
| **报告版本与日期** | v4.0 / 2026年12月16日 |

---

## 1环境与规划

### 1.1项目概况与改造目标

本组在`openEuler 24.03 LTS SP3`（`uname -m`输出为`x86_64`）与VMware Workstation虚拟化环境下，受宿主机16 GB物理内存配额限制，采用**3节点双重合并方案**（每台分配2 GB内存、2 vCPU，总计6 GB，满足多节点高可用物理隔离），将原有单机架构改造为完整高可用链路：`客户端→DNS（BIND 9）→VIP（Keepalived）→负载均衡（HAProxy 3.0）→Web×2（Nginx 1.24 + PHP-FPM 8.3）→MySQL 8.0`。可访问性通过内网正/反向DNS统一解析至VIP落实；高可用通过Keepalived VRRP非抢占漂移与HAProxy主动健康检查落实；数据可靠性通过MySQL最小权限授权、来源IP限制及`mysqldump`逻辑备份恢复落实；可运维性通过`ops`运维账号sudo提权、本地离线YUM源、`chrony`亚毫秒级时间同步及整组`oe-q01-start`/`oe-q01-done`快照落实。

### 1.2节点规划与环境规划表

**表1-1环境规划表**

| 主机名（FQDN） | IP地址 | 角色 | 关键软件与端口 | 备注 |
| :--- | :--- | :--- | :--- | :--- |
| `portal-lb01.lab.local` | `192.168.29.21` | 负载均衡（主）+ Web节点1 | HAProxy 3.0（`192.168.29.100:80`）；Keepalived 2.2.8（VRRP优先级100）；Nginx 1.24（`192.168.29.21:80`, `127.0.0.1:80`）；PHP-FPM 8.3（`/run/php-fpm/www.sock`） | 初始持有VIP；进程与端口解耦 |
| `portal-lb02.lab.local` | `192.168.29.22` | 负载均衡（备）+ Web节点2 | HAProxy 3.0（`192.168.29.100:80`）；Keepalived 2.2.8（VRRP优先级90）；Nginx 1.24（`192.168.29.22:80`, `127.0.0.1:80`）；PHP-FPM 8.3（`/run/php-fpm/www.sock`） | VRRP备节点；`rsync`站点同源 |
| `portal-db01.lab.local` | `192.168.29.41` | 数据库+ DNS解析+内网时间源 | MySQL 8.0.46（`3306/tcp`，仅放行`.21/.22/.1`）；BIND 9.18（`53/tcp`, `53/udp`）；chronyd（`123/udp`） | 业务库`portal_db` +备份目录`/opt/backup/mysql` |
| （VIP，不占主机名） | `192.168.29.100` | 浮动入口地址 | 由Keepalived绑定/漂移至`ens160:vip` | 禁止写入`/etc/hosts` |
| 宿主机/内网测试端 | `192.168.29.1`（或`.41`） | 测试客户端 | 浏览器、`curl`、`dig`、`nslookup`、`ab` | 复用宿主机VMnet2网卡及内网节点 |

### 1.3拓扑与合并方案

```mermaid
flowchart LR
    C["Client / Test Host<br/>192.168.29.1 / .41<br/>curl · dig · ab"]
    DNS["DNS + MySQL + NTP<br/>portal-db01.lab.local<br/>192.168.29.41<br/>BIND 53 | MySQL 3306 | NTP 123"]
    VIP["VIP Entry<br/>192.168.29.100:80<br/>Keepalived VRRP (VRID 51)"]
    LB1["LB Primary + Web1<br/>portal-lb01.lab.local<br/>192.168.29.21<br/>HAProxy VIP:80 | Nginx .21:80 + PHP-FPM"]
    LB2["LB Backup + Web2<br/>portal-lb02.lab.local<br/>192.168.29.22<br/>HAProxy VIP:80 | Nginx .22:80 + PHP-FPM"]

    C -- "1. DNS Query (UDP/TCP 53)" --> DNS
    DNS -. "A Record -> 192.168.29.100" .-> C
    C -- "2. HTTP 80" --> VIP
    VIP -- "VRRP Prio 100" --> LB1
    VIP -. "VRRP Prio 90 (Failover)" .-> LB2
    LB1 -- "3. Round-Robin HTTP 80" --> LB2
    LB1 -. "rsync /var/www/portal" .-> LB2
    LB1 -- "4. MySQL 3306/tcp" --> DNS
    LB2 -- "4. MySQL 3306/tcp" --> DNS
```

**图1-1本方案链路拓扑图**

链路各跳作用与失败后果说明：第一跳由`portal-db01`上的BIND 9将`www.portal-g29.portal.edu.cn`解析为VIP `192.168.29.100`，若该跳解析错误或指向单台真实节点则高可用完全失效；第二跳VIP由Keepalived通过VRRP协议在`portal-lb01`与`portal-lb02`间唯一持有，若主节点宕机则1秒内漂移至备节点，若防火墙未放行VRRP将引发脑裂；第三跳HAProxy监听`VIP:80`并以轮询算法将请求分发到两台真实Nginx节点，若后端某台Web宕机则主动健康检查自动摘除，避免持续502；第四跳两台Nginx+PHP-FPM通过`192.168.29.%`授权账号访问`portal-db01:3306`读取业务数据，若授权Host不覆盖或数据库停机则动态页面无法读取数据。本设计的核心重点在于**DNS→VIP→HAProxy的入口解耦**以及合并场景下**LB（HAProxy绑定VIP:80）与Web（Nginx绑定真实IP:80）的进程与端口完全解耦**。

**表1-2节点方案与合并方案对比**

| 方案 | 节点构成 | 节点数 | 受影响的验收指标 | 保持指标不降低的措施 |
| :--- | :--- | :---: | :--- | :--- |
| 标准方案 | DNS 1 + LB 2 + Web 2 + DB 1 | 6 | 无 | 按任务书逐项实施 |
| 官方合并方案一 | DNS与DB合并到`portal-db01` | 5 | DNS与DB共享主机资源 | 限制MySQL `innodb_buffer_pool_size=128M`避免内存争抢；保留整组快照与`mysqldump`备份 |
| 官方合并方案二 | LB备机与Web节点2合并 | 5 | 故障时同时损失1台备LB与1台Web | 任一时刻仍保留1台LB与1台Web存活 |
| **本组采用（双合并方案）** | **`portal-lb01`（LB主+Web1）+ `portal-lb02`（LB备+Web2）+ `portal-db01`（DB+DNS+NTP）** | **3** | 单机承接两类角色，需防止80端口冲突与停Web误停LB | ① LB采用HAProxy绑定`VIP:80`（`ip_nonlocal_bind=1`），Web采用Nginx显式绑定真实IP `:80`，进程完全独立，停`nginx`不影响`haproxy`/`keepalived`；② LB主备与Web×2严格落在两台物理隔离的虚拟机上，不触碰“单机多实例”红线；③ 全部切换计时、分摊偏差率、并发压测指标均按原标准从严验收 |

### 1.4基线配置

**表1-3基线配置核对表**

| 配置项 | 操作要点 | 校验命令与结果 |
| :--- | :--- | :--- |
| 主机名与hosts | `hostnamectl set-hostname`设FQDN；各节点`/etc/hosts`写入3节点真实IP与FQDN（不含VIP） | `hostnamectl status; getent hosts portal-lb01.lab.local portal-lb02.lab.local portal-db01.lab.local`→返回三台正确FQDN与`.21/.22/.41`（见图1-3） |
| 防火墙 | 启用`firewalld`：LB/Web放行`ssh`、`80/tcp`、`443/tcp`、`vrrp`协议；DB/DNS放行`ssh`、`53/tcp`、`53/udp`、`123/udp`及源IP限定的`3306/tcp` | `sudo firewall-cmd --list-all`→规则与最小权限规划一致（见图1-3） |
| 时间同步 | `portal-db01`设为内网NTP源（`local stratum 10`, `allow 192.168.29.0/24`）；`lb01`/`lb02`指向`192.168.29.41 iburst` | `chronyc tracking`→`lb01`偏差`0.000038 s`，`lb02`偏差`0.000126 s`，均远小于1 s，`Leap status: Normal`（见图1-2） |
| 本地YUM源 | 挂载ISO至`/mnt/iso`并构建`/opt/local-repo`（377个RPM包），禁用全部公网`.repo` | `dnf repolist enabled`仅显示`local-iso`与`local-packages`；纯断网下`sudo dnf install -y tree`成功安装`tree-2.1.1-2.oe2403sp3.x86_64`（见图1-3） |
| 运维账号 | 创建`ops`加入`wheel`组，配置`/etc/sudoers.d/ops`提权；`/etc/ssh/sshd_config`设置`PermitRootLogin no` | `id ops`显示`groups=1000(ops),10(wheel)`；`sudo -l`可提权；`grep '^PermitRootLogin' /etc/ssh/sshd_config`输出`PermitRootLogin no`（见图1-3） |
| SELinux | `lb01`/`lb02`启用`Enforcing`模式并放行`httpd_can_network_connect`、`httpd_can_network_connect_db`、`haproxy_connect_any`布尔值 | `getenforce`返回`Enforcing`；`getsebool -a`显示三项布尔值均为`on`（见图1-3） |
| 统一目录与备份 | 统一建立`/var/www/portal`、`/opt/backup/configs`、`/opt/backup/mysql` | `ls -ld /var/www/portal /opt/backup /opt/backup/configs /opt/backup/mysql`权限与属主完整（见图1-3） |

**SELinux策略与拦截定位说明**：`portal-lb01`与`portal-lb02`采用`Enforcing`强制模式，并持久化开启`httpd_can_network_connect=1`、`httpd_can_network_connect_db=1`和`haproxy_connect_any=1`，以允许PHP-FPM通过网络访问远程`192.168.29.41:3306`及HAProxy连接后端Web。实操中由于虚拟机镜像初始为`SELINUX=disabled`（全盘文件上下文为`unlabeled_t`），直接切`enforcing`重启时控制台报`avc: denied { map } path="/etc/ld.so.cache" tcontext=...:unlabeled_t`拦截`rsyslog`/系统服务启动；通过在GRUB内核行临时追加`enforcing=0`完成全盘`/.autorelabel`重标后再正常进入`Enforcing`模式，彻底解决该问题。

**防火墙放行策略与3306最小暴露原则**：`portal-lb01/lb02`仅放行`22/tcp`、`80/tcp`、`443/tcp`及VRRP协议（协议号112）；`portal-db01`仅放行`22/tcp`、`53/tcp+udp`、`123/udp`，并通过`firewalld`富规则将`3306/tcp`严格限定为仅允许来自`192.168.29.21/32`、`192.168.29.22/32`与运维测试端`192.168.29.1/32`。数据库3306端口绝不能对全网段放行，因为一旦网段内其他主机被攻破或存在扫描器，直接暴露的数据库端口将面临口令爆破、未授权利用与数据拖库风险，必须遵循“仅对应用层白名单放通”的纵深防御原则。

![图1-3基线配置核验](../evidence/fig1-3_baseline_check.png)

### 1.5时间同步与基线快照

![图1-2时间同步状态核验](../evidence/fig1-2_chrony_date.png)

**图1-2时间同步状态核验（节点间偏差≤ 1 s）**

**表1-4基线快照清单**

| 快照名 | 拍摄时间 | 覆盖节点 | 用途 | 状态 |
| :--- | :--- | :--- | :--- | :--- |
| `oe-q01-start` | 2026-12-11 11:51–11:59 | 全部3节点（`lb01`/`lb02`/`db01`） | 故障演练统一恢复基线（全链路就绪、故障注入前） | 已拍摄并完成回滚验证 |
| `oe-q01-done` | 2026-12-11 12:27–12:32 | 全部3节点（`lb01`/`lb02`/`db01`） | 收尾留档，证明最终环境与规划表一致 | 已拍摄 |

![图1-4 VMware整组快照清单](../evidence/fig1-4_snapshots_list.png)

---

## 2 DNS部署

### 2.1区域与记录规划

**表2-1 DNS区域与记录规划**

| 区域 | 类型 | 区域文件 | 关键记录（名称-类型-值- TTL） |
| :--- | :--- | :--- | :--- |
| `portal.edu.cn` | 正向（master） | `/var/named/portal.edu.cn.zone` | `www.portal-g29.portal.edu.cn.` `A` `192.168.29.100` TTL `300`；`@` `NS` `portal-db01.lab.local.` |
| `29.168.192.in-addr.arpa` | 反向（master） | `/var/named/29.168.192.rev` | `100` `PTR` `www.portal-g29.portal.edu.cn.` TTL `300`；`21/22/41`分别指向对应节点FQDN |
| `lab.local` | 正向（master） | `/var/named/lab.local.zone` | `portal-db01` `A` `192.168.29.41`；`portal-lb01` `A` `192.168.29.21`；`portal-lb02` `A` `192.168.29.22` |

### 2.2 named.conf与区域文件关键片段

配置文件路径：`/etc/named.conf`（L30–L46，修改时间2026-12-11 11:50，详见附件`configs/named.conf`）：

```conf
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
```

校验与重载闭环记录：`named-checkconf /etc/named.conf`（无报错返回0）→`named-checkzone portal.edu.cn /var/named/portal.edu.cn.zone`（`loaded serial 2026121101 OK`）→`named-checkzone 29.168.192.in-addr.arpa /var/named/29.168.192.rev`（`OK`）→`systemctl reload named`→客户端`dig`正反向解析均返回`NOERROR`与预期记录。

### 2.3 A记录目标的设计决策（核心）

本组明确决定将`www.portal-g29.portal.edu.cn`的A记录指向**Keepalived浮动VIP（`192.168.29.100`）**，而非某台真实节点IP。理由如下：第一，若A记录指向某台真实LB或Web节点（如`.21`），当该节点宕机时，DNS仍会持续向客户端返回失效IP，客户端必须等待本地与递归DNS的TTL缓存过期且依赖运维人工修改区域文件重载，期间业务完全中断，后端的高可用集群形同虚设；第二，指向VIP后，VIP由Keepalived通过VRRP在`portal-lb01`与`portal-lb02`之间自动漂移（本组实测漂移< 1秒），客户端始终只需访问同一个入口IP，主备切换对上层域名解析与客户端完全透明，TTL可安全设为300 s；第三，反向区域同步为`192.168.29.100`建立PTR记录指向站点FQDN，避免出现“正解通、反解错”导致日志审计与反垃圾/安全校验异常。

### 2.4反向区域与PTR配置

本组业务网段为`192.168.29.0/24`，按反向解析网段倒序换算规则，反向区域名称为**`29.168.192.in-addr.arpa`**，入口地址主机位`100`对应PTR记录`100 IN PTR www.portal-g29.portal.edu.cn.`。PTR与正向A记录必须成对维护，确保安全日志审计、监控溯源及需要反向验证的应用能够双向互证。

![图2-1反向解析验证](../evidence/fig2-1_dns_ptr.png)

**图2-1反向解析验证：入口地址→域名**

### 2.5客户端解析验证

**表2-2 dig/nslookup解析验证记录**

| 项目 | 执行命令 | ANSWER段关键内容 | TTL | 结论 |
| :--- | :--- | :--- | :---: | :--- |
| 正向A记录 | `dig www.portal-g29.portal.edu.cn A +noall +answer` | `www.portal-g29.portal.edu.cn. 300 IN A 192.168.29.100` | 300 | 与规划一致（指向VIP） |
| 域内NS | `dig portal.edu.cn NS +noall +answer` | `portal.edu.cn. 300 IN NS portal-db01.lab.local.` | 300 | 与规划一致 |
| 反向PTR | `dig -x 192.168.29.100 +noall +answer` | `100.29.168.192.in-addr.arpa. 300 IN PTR www.portal-g29.portal.edu.cn.` | 300 | 与正向A记录互证 |
| `nslookup`交叉验证 | `nslookup www.portal-g29.portal.edu.cn 192.168.29.41` | `Name: www.portal-g29.portal.edu.cn`, `Address: 192.168.29.100` | — | 与`dig`结果完全一致 |

![图2-2正向解析验证](../evidence/fig2-2_dns_a.png)

**图2-2正向解析验证：域名→VIP**

---

## 3 Web与数据库

### 3.1双节点Web部署

**表3-1双节点部署核对表**

| 项目 | `portal-lb01`（`192.168.29.21`） | `portal-lb02`（`192.168.29.22`） | 一致性判定 |
| :--- | :--- | :--- | :--- |
| 系统与架构 | openEuler 24.03 LTS SP3 / `x86_64` | 同左 | 一致 |
| Nginx版本与监听 | `nginx/1.24.0`；监听`192.168.29.21:80`、`127.0.0.1:80` | `nginx/1.24.0`；监听`192.168.29.22:80`、`127.0.0.1:80` | 一致（按节点真实IP绑定） |
| PHP-FPM版本与监听 | `PHP 8.3.37 (fpm-fcgi)`；`unix:/run/php-fpm/www.sock` | 同左 | 一致 |
| 站点根目录 | `/var/www/portal` | `/var/www/portal` | 一致 |
| 虚拟主机配置 | `/etc/nginx/conf.d/portal.conf`（仅`listen` IP差异） | `/etc/nginx/conf.d/portal.conf` | 除监听IP外无差异 |
| 服务状态 | `nginx: active`, `php-fpm: active` | `nginx: active`, `php-fpm: active` | 一致（`active`） |

**Nginx与PHP-FPM协作关系**：Nginx负责HTTP连接处理、静态文件响应及FastCGI协议封装转发，遇到`.php`动态请求时经`fastcgi_pass unix:/run/php-fpm/www.sock;`交给本机PHP-FPM进程池解释执行。本组选择**Unix Domain Socket**而非TCP `127.0.0.1:9000`，原因在于Nginx与PHP-FPM部署在同一节点内，Unix Socket省去了TCP协议栈封包与端口开销、延迟更低，且通过文件权限控制更安全（将`/etc/php-fpm.d/www.conf`中`user`/`group`/`listen.owner`/`listen.group`统一设为`nginx`，避免默认`apache`用户导致的`Permission denied` 502错误）；仅当Nginx与PHP-FPM跨主机分离部署时才需要使用TCP监听并限制来源地址。

### 3.2站点同源同步

本组采用基于SSH免密密钥的**`rsync`增量推送机制**：以`portal-lb01`作为发布主节点，变更站点代码后手工或接入发布脚本执行推送命令同步至`portal-lb02`（并可按需配合`--exclude='cache/' --exclude='uploads/'`排除运行时目录）：

```bash
# 在 portal-lb01 执行同源推送
rsync -avz --delete /var/www/portal/ ops@portal-lb02:/var/www/portal/

# 两节点分别计算站点目录聚合哈希
find /var/www/portal -type f -exec md5sum {} \; | sort | md5sum
```

**校验结论**：两节点`/var/www/portal`站点目录聚合MD5哈希完全一致，均为**`46e304ba86a539852279895a2bbe32e7`**；同步后`info.php`、`index.php`、`healthz.php`在两台节点上返回一致的应用逻辑与PHP 8.3.37版本。

### 3.3动态测试页`info.php`

**表3-2两节点`info.php`输出对比**

| 输出项 | 从`portal-lb01`访问的结果 | 从`portal-lb02`访问的结果 | 说明 |
| :--- | :--- | :--- | :--- |
| `hostname` | `portal-lb01.lab.local` | `portal-lb02.lab.local` | 区分后端来源的主依据 |
| `SERVER_ADDR` | `192.168.29.21` | `192.168.29.22` | 经HAProxy反代后仍反映真实Web IP |
| `PHP_VERSION` | `8.3.37` | `8.3.37` | 两节点版本严格一致 |
| `REMOTE_ADDR` | 直连`192.168.29.21`；经LB为`192.168.29.21`或`.22` | 直连`192.168.29.22`；经LB为`192.168.29.21`或`.22` | 经VIP访问时显示当前持有VIP的LB地址，佐证转发链路 |
| `DB_STATUS` / `DB_ROWS` | `CONNECTED (192.168.29.41:3306/portal_db)` / `5` | `CONNECTED (192.168.29.41:3306/portal_db)` / `5` | 实时读取`notices`表业务数据 |

![图3-1双节点动态页输出对比](../evidence/fig3-1_web_info_compare.png)

**图3-1双节点同源校验与`info.php`输出对比**

### 3.4 MySQL部署与安全加固

在`portal-db01`（`192.168.29.41`）通过纯本地离线YUM源安装`mysql-server-8.0.46-1.oe2403sp3.x86_64`与`mysql-8.0.46-1.oe2403sp3.x86_64`（同时补全条件依赖`mysql-selinux`）。在`/etc/my.cnf`中配置`innodb_buffer_pool_size=128M`、`character-set-server=utf8mb4`、`bind-address=0.0.0.0`（配合`firewalld`富规则将3306仅开放给`.21/.22/.1`）。启动`mysqld`完成数据目录初始化后，设置强口令保护`'root'@'localhost'`，删除全部匿名账号、删除非本地`root`账号、移除`test`库并刷新权限表。

### 3.5业务库与最小权限账号

**表3-3数据库账号授权核对（含`SHOW GRANTS`结果）**

| 账号 | 授权对象 | Host范围 | 权限 | 验证结果 |
| :--- | :--- | :--- | :--- | :--- |
| `portal_app` | `portal_db.*` | `'192.168.29.%'`（覆盖`.21`、`.22`） | `SELECT, INSERT, UPDATE`（最小业务权限，无`DROP`/`GRANT`） | `SHOW GRANTS`与两台Web `mysql -h 192.168.29.41`直连查询均通过（见图3-2） |
| `portal_app`（反面对照） | `portal_db.*` | 仅`'192.168.29.21'`或`'localhost'` | `SELECT` | 不推荐：流量轮询到`portal-lb02`（`.22`）时立即报`Access denied` |
| `portal_bak` | `portal_db.*` + `*.*`（`PROCESS`） | `'localhost'` | `SELECT, LOCK TABLES, SHOW VIEW, TRIGGER, PROCESS` | 专用于本机`mysqldump --single-transaction`逻辑备份，已通过备份测试 |

**典型报错与排查顺序**：若Web节点连库报`Access denied for user 'portal_app'@'192.168.29.22'`，严禁盲目改PHP代码，应严格按“① 在Web节点用`mysql -h 192.168.29.41 -u portal_app -p portal_db`命令行直连剥离代码因素→② 在数据库端执行`SHOW GRANTS`核对Host通配范围→③ 调整为网段授权`'192.168.29.%'`并`FLUSH PRIVILEGES`→④ 在两台Web节点分别直连复核后再测PHP页面”的闭环排查。

![图3-2 Web到DB链路连通验证](../evidence/fig3-2_web_db_grants.png)

**图3-2 MySQL最小权限核对与Web→DB链路连通验证**

### 3.6备份与恢复演练

**表3-4备份与恢复记录**

| 项目 | 记录 | 说明 |
| :--- | :--- | :--- |
| 备份命令 | `mysqldump -u portal_bak -p'***' --single-transaction --routines portal_db > /opt/backup/mysql/portal_db_20261211.sql` | 在`oe-q01-start`快照保护下执行 |
| 备份文件大小 | `2.8 KB`（`ls -lh`输出`2.8K`） | 含`notices`表结构与全部5条业务数据 |
| 备份耗时 | **`62 ms`**（0.062 s） | 毫秒时间戳差值精确测量 |
| 误删操作 | `DELETE FROM notices WHERE id >= 4;` | 误删后`SELECT COUNT(*)`由5行骤降至**3行** |
| 恢复命令 | `mysql -u root -p'***' portal_db < /opt/backup/mysql/portal_db_20261211.sql` | 确认`portal_db`存在后直接导入恢复 |
| 恢复耗时 | **`38 ms`**（0.038 s） | 毫秒时间戳差值精确测量 |
| 一致性校验 | `SELECT COUNT(*) AS after_restore_cnt FROM notices;`返回**5**；5条`id/code/title`记录与删除前逐行一致 | 恢复前后行数与关键字段100%吻合 |
| 结论 | **数据完全一致，备份恢复链路有效（总耗时100 ms）** | 见图3-3 |

![图3-3 MySQL备份误删与恢复演练](../evidence/fig3-3_mysql_backup_restore.png)

**图3-3 MySQL `mysqldump`备份、模拟误删与恢复验证**

---

## 4负载均衡与高可用

### 4.1调度算法与取舍

本组在HAProxy后端池`portal_web_back`中选用**`roundrobin`（标准轮询）**算法。原因在于两台Web节点（`portal-lb01`与`portal-lb02`）硬件配置完全对等（均为2 GB内存、2 vCPU），且当前学院门户动态页面属于无本地Session粘性需求的读库展示服务，轮询算法能够实现最均匀的请求分摊与最高的总体吞吐。未选择`source`/`ip_hash`是因为其在内网NAT/校园网统一出口场景下存在明显副作用：① 同一出口IP的全部并发会被压到同一台后端导致严重负载倾斜；② 节点扩缩容时哈希环漂移引发大面积会话失效；③ 单台后端宕机时该IP段用户会集中受影响。

### 4.2 upstream与健康检查

**表4-1 HAProxy后端与健康检查关键参数（`/etc/haproxy/haproxy.cfg` L31–L39）**

| 参数 | 本组取值 | 说明与理由 |
| :--- | :--- | :--- |
| 调度算法 | `balance roundrobin` | 两台等价节点，无会话粘性需求，分摊最均衡 |
| 健康检查方式 | 主动HTTP检查（`option httpchk` + `http-check send meth GET uri /healthz.php ver HTTP/1.1 hdr Host www.portal-g29.portal.edu.cn` + `http-check expect status 200`） | 相比仅做TCP探测，主动HTTP检查能验证Nginx+PHP-FPM应用层真正返回200；独立轻量探针避免DB抖动误伤Web健康态 |
| 检测周期与阈值 | `check inter 2000ms fall 2 rise 2` | 每2 s探测一次，连续失败2次（≤ 4 s）自动摘除，恢复后连续成功2次（≤ 4 s）重新拉回 |
| 失败重调度 | `option redispatch` + `retries 3` | 后端连接失败时自动重试并重新调度至健康节点，避免502直达客户端 |
| 超时参数 | `timeout connect 3s` / `timeout client 30s` / `timeout server 30s` / `timeout check 3s` | 快速失败且不超出业务容忍度 |
| 会话保持 | 无 | 纯展示读库页面，无需粘性会话 |

**健康检查摘除观察记录**：在`portal-lb02`执行`sudo systemctl stop nginx`停止Web2服务，等待5 s让主动健康检查完成摘除后，从客户端连续发起20次域名访问请求，**第1至第20次请求全部（20/20）返回`HTTP=200`且全部路由至`portal-lb01.lab.local`，观察窗口内502次数为0**；随后在`portal-lb02`执行`sudo systemctl start nginx`，等待5 s（满足`inter 2000ms rise 2`）后再次发起4次请求，流量立即自动恢复为`portal-lb01`与`portal-lb02` 1:1交替响应（见图4-2）。

### 4.3 Keepalived与VRRP

**表4-2 Keepalived参数对照（`/etc/keepalived/keepalived.conf` L1–L32）**

| 参数 | `portal-lb01`（主节点） | `portal-lb02`（备节点） |
| :--- | :--- | :--- |
| `router_id` | `portal-lb01` | `portal-lb02` |
| `state` | `BACKUP`（配合`nopreempt`生效，靠最高优先级当选主） | `BACKUP` |
| `priority` | `100` | `90`（差值10，配合降权`-20`清晰触发主备切换） |
| `virtual_router_id` | `51`（两节点严格一致） | `51` |
| `advert_int` | `1`（1 s VRRP通告周期） | `1` |
| `authentication` | `auth_type PASS`（口令已配置并加密留存，不入正文） | 与主节点一致 |
| `nopreempt` | **启用**（`nopreempt`） | **启用**（`nopreempt`） |
| `track_script` | `chk_haproxy`（`/etc/keepalived/chk_haproxy.sh`，每2 s检测`haproxy`存活，异常`weight -20`） | 与主节点一致 |
| `virtual_ipaddress` | `192.168.29.100/24 dev ens160 label ens160:vip` | `192.168.29.100/24 dev ens160 label ens160:vip` |

**脑裂防范与唯一性核验**：为防止主备同时持有VIP引发ARP表冲突、TCP连接随机漂移与业务异常，本组采取四重措施：① 两台节点`firewalld`均显式放行VRRP协议（`rule protocol value="vrrp" accept`），确保二层组播心跳畅通；② 统一启用`nopreempt`非抢占模式（且两台`state`均设`BACKUP`使该参数严格生效），避免网络瞬时抖动造成VIP反复抢占；③ 配置`chk_haproxy`健康追踪脚本，防止进程挂死但VIP未释放的“僵死主节点”；④ 每次切换前后均使用双节点`ip addr show ens160`结合客户端`arping -c 3 -I ens160 192.168.29.100`校验回复MAC地址唯一（切换前唯一为`00:0C:29:A1:1B:39`，切换后唯一为`00:0C:29:65:CD:8C`）。

### 4.4负载分担统计

**表4-3 20次请求分担统计（明细见附件`evidence/E-01.txt` L3–L22）**

| 统计批次 | `portal-lb01`次数 | `portal-lb02`次数 | 合计 | 偏差率 | 判定（≤ 20%） |
| :--- | :---: | :---: | :---: | :---: | :---: |
| 第1批（正常轮询1–20） | **10** | **10** | 20 | **0.0%** | **合格** |
| 复测批（停`lb02` `nginx`后） | **20** | **0** | 20 | 100%（预期摘除，0次502） | **合格（故障摘除场景）** |

偏差率按$|N_1 - N_2| \div (N / 2) \times 100\%$计算：代入本组正常轮询数据得$|10 - 10| \div 10 \times 100\% = \mathbf{0.0\%}$（≤ 20%），判定**合格**。

![图4-1 VIP归属与Keepalived状态](../evidence/fig4-1_vip_keepalived.png)

**图4-1 VIP归属（唯一持有）与Keepalived状态日志**

![图4-2 20次请求分摊与Web故障摘除](../evidence/fig4-2_lb_20req_and_web_failover.png)

**图4-2 20次请求负载分担统计与停用Web2自动摘除验证**

---

## 5全链路验收与故障切换（核心）

### 5.1逐跳验收

**表5-1逐跳验收证据表（从`oe-q01-start`恢复后实测）**

| 跳 | 验证目标 | 执行命令 | 实际结果 | 证据位置 |
| :---: | :--- | :--- | :--- | :--- |
| ① 解析 | 域名解析到VIP而非单台节点 | `dig www.portal-g29.portal.edu.cn A +noall +answer` | `300 IN A 192.168.29.100` | 图5-1 |
| ② VIP可达 | VIP由单台LB唯一持有且响应ARP | `ip addr show ens160 \| grep 29.100`；`arping -c 3 -I ens160 192.168.29.100` | 仅`portal-lb01`持有；3/3回复MAC `00:0C:29:A1:1B:39` | 图5-1、附件`F-01.txt` |
| ③ LB转发 | 请求经LB到达后端且日志可证 | `curl -sI http://www.portal-g29.portal.edu.cn/`；`nl -ba /var/log/nginx/portal_access.log \| tail -n 5` | `HTTP/1.1 200 OK`；`/var/log/nginx/portal_access.log` L2964记录`HEAD /` 200 | 图5-1 |
| ④ Web分摊 | 多次请求交替落到两台不同Web | `for i in 1..6; do curl -s .../info.php \| grep hostname; done` | `portal-lb02`与`portal-lb01`精准3:3交替 | 图5-1、附件`F-02.txt` |
| ⑤ DB读取 | 页面数据来自MySQL 8.0而非硬编码 | `mysql -h 192.168.29.41 -u portal_app -p'***' portal_db -e "SELECT id,code,title FROM notices LIMIT 1;"` | 返回`[ADM-2026-001]`，与页面`DB_SAMPLE`逐字一致 | 图5-1 |
| ⑥ 整链 | 经域名一次性贯通全链路 | `date && curl -s http://www.portal-g29.portal.edu.cn/info.php` | 返回`200 OK`、`PHP 8.3.37`、`DB_STATUS: CONNECTED`、`DB_ROWS: 5`及实时公告行 | 图5-1 |

![图5-1全链路逐跳访问验收](../evidence/fig5-1_fullchain_hop_by_hop.png)

**图5-1全链路逐跳验收结果（域名→VIP→LB→Web→DB）**

### 5.2主备切换计时

严格遵守红线④，先将3台虚拟机统一恢复至`oe-q01-start`干净快照后执行主备切换演练：在`portal-lb01`停止`keepalived`，同时客户端以0.5 s间隔持续`curl`探测并记录毫秒级时间戳。

**表5-2主备切换过程计时（明细见附件`evidence/F-10.txt`、`evidence/F-11.txt`）**

| 事件 | 时刻（精确到毫秒） | 相对$t_0$ | 证据 |
| :--- | :---: | :---: | :--- |
| $t_0$在`portal-lb01`执行`sudo systemctl stop keepalived` | `12:27:03.308` | `0.00 s` | 图5-2、附件`F-10.txt` |
| `portal-lb02`上检测到VIP `192.168.29.100`接管上线 | `12:27:04.292` | **`+0.98 s`** | 图5-2（VIP漂移< 1 s，≤ 30 s） |
| `portal-lb01`上VIP完全释放消失 | `12:27:04.361` | `+1.05 s` | 图5-2、`ip addr`输出 |
| 切换前客户端最后一次成功请求（`seq=05`） | `12:27:03.822` | `+0.51 s` | 附件`F-10.txt`循环`curl`日志 |
| 切换瞬间失败探测（`seq=06`，`http=000`） | `12:27:04.342` | `+1.03 s` | 仅1次探测失败 |
| 切换后客户端第一次恢复成功（`seq=07`，`http=200`） | `12:27:05.854` | `+2.55 s` | 附件`F-10.txt`循环`curl`日志 |
| **业务中断时长（计算值）** | **`2.03 s`** | **≤ 30 s判定：通过** | 计算式：`12:27:05.854 - 12:27:03.822 = 2.032 s` |
| 切换后域名访问验证 | `HTTP 200` + `DB_ROWS: 5` | — | 图5-2（`arping` MAC变为`00:0C:29:65:CD:8C`） |
| VIP唯一性核对（双节点`ip addr`） | 仅`portal-lb02`持有VIP，无脑裂 | — | 图5-2、附件`F-11.txt` |

![图5-2 Keepalived主备切换计时与无脑裂核对](../evidence/fig5-2_keepalived_failover_timing.png)

**图5-2切换过程请求连续性计时、VIP唯一性及`nopreempt`验证**

### 5.3恢复与回切策略

本组在两台Keepalived节点均启用了**`nopreempt`（非抢占模式）**。当我们在`12:27:20`在`portal-lb01`执行`sudo systemctl start keepalived`恢复主节点服务并等待4 s后，双节点`ip addr`核对显示VIP `192.168.29.100`依然稳定保持在`portal-lb02`上、未发生回切（见图5-2底部）。在生产环境中启用非抢占策略可以避免原主节点刚恢复但尚未完全稳定时立即抢占VIP引起的第二次免费ARP刷新与业务短暂中断，仅待人工确认原主节点彻底健康后在维护窗口择机切回，对线上业务稳定性最为友好。

### 5.4根因诊断

**表5-3三类根因排查记录**

| 根因类别 | 排查命令 | 观察到的事实 | 结论与处理 |
| :--- | :--- | :--- | :--- |
| 解析链路：A记录指向真实节点而非VIP | `dig www.portal-g29.portal.edu.cn +noall +answer`；双节点`ip addr \| grep 29.100` | 返回`A 192.168.29.100`（VIP），且停`lb01`后`arping`证实VIP已切至`lb02` MAC `00:0C:29:65:CD:8C`，域名访问不中断 | **已按证据排除**：A记录正确指向VIP，不存在单节点解析绑定隐患 |
| 数据链路：账号Host未覆盖Web来源/恢复不一致 | `SHOW GRANTS FOR 'portal_app'@'192.168.29.%'`；两台Web分别`mysql -h 192.168.29.41`直连；`SELECT COUNT(*)` | 授权覆盖整个`192.168.29.%`网段，`.21`与`.22`直连均返回5行；备份误删恢复前后均为5行一致 | **已按证据排除**：但实操中发现若仅授权单机IP会在轮询至另一台Web时立刻失败 |
| 内容链路：两节点站点内容不同源 | 两节点分别执行`find /var/www/portal -type f -exec md5sum {} \; \| sort \| md5sum`；对比`info.php` | 初始推送因`known_hosts`首次校验未建立导致`rsync`中断、`lb02`报404；经`ssh-keyscan`与重推后两台聚合哈希一致为`46e304ba86a539852279895a2bbe32e7` | **实际遇到并根治**：建立免密+主机指纹信任并每次发布后强制执行聚合哈希校验 |

### 5.5论证：为什么“单独都能通”不等于“整链能通”

在分布式Web集群中，单节点服务自检正常绝不意味着整条业务链路畅通，本质上源于逐跳契约依赖、跨机隐性约束与故障级联放大三层机理。首先，完整请求需依次跨越DNS、Keepalived VIP、HAProxy反代、Nginx+PHP-FPM及MySQL五个环节，单点测试仅验证了各组件自身进程存活（如`systemctl is-active`为`active`），并未校验环与环之间的地址、协议、端口与权限契约；例如本组部署初期，单测`portal-lb01`的Nginx正常返回200，但因`portal-db01`尚未就绪导致`info.php`连库超时超过HAProxy的`timeout check 3s`，结果整链通过VIP访问直接返回`503 Service Unavailable`，直到拆分轻量的`/healthz.php`探针并设置1 s连库超时才恢复。其次，许多单机环境下默认成立的配置在多节点集群中会转化为致命的隐性约束，例如MySQL账号默认仅授权`localhost`会在Web跨机访问时触发`Access denied`，防火墙默认未放行VRRP协议（112号）会让单机均正常的Keepalived双双抢占VIP陷入脑裂，而站点文件仅在主Web修改却未完成`rsync`同步（如本组首次同步遇SSH主机指纹拦截导致`lb02`返回404）会在轮询分摊后造成50%请求报错。最后，结合本组链路图分析，全链路中最脆弱的一跳是单点承载的`portal-db01`（同时承担DNS解析与MySQL数据存储），其次是DNS的A记录目标设计与数据库Host授权策略；必须通过“A记录严格指向VIP + 300 s合理TTL + MySQL最小网段权限与定期备份+发布后MD5聚合校验+独立健康检查脚本”形成端到端闭环加固，才能将“各自能通”真正转化为“整链高可用”。（本段实际字数：635字）

### 5.6最脆弱一跳与加固优先级

按“故障概率×影响面”由高到低排序，本组链路的三处薄弱点为：① **第一优先级：`portal-db01`数据库与DNS单点**（故障直接导致全站域名无法解析且动态数据全面中断，下次改造优先拆分为MySQL主从复制+ BIND主从DNS）；② **第二优先级：DNS A记录指向与防火墙VRRP策略配置错位**（人为变更极易使高可用或脑裂防护失效，需纳入变更前校验脚本）；③ **第三优先级：手工`rsync`站点同步延迟**（需升级为基于Git Hook或`lsyncd`的自动同步与发布后自动哈希门禁）。

---

## 6部署手册

### 6.1手册使用说明

- **前置条件**：3台`openEuler 24.03 LTS SP3 x86_64`虚拟机（各2 GB内存、2 vCPU），挂载同一自定义`VMnet2`（Host-Only，`192.168.29.0/24`，关DHCP）；离线本地仓库`/opt/local-repo`（377个RPM包）与光盘`/mnt/iso`就绪；运维统一使用`ops`（sudo提权）。
- **预计耗时**：总计约45分钟（基线10 min、DNS 5 min、Web+同源10 min、MySQL 10 min、HAProxy+Keepalived 10 min）。
- **变更影响与回滚点**：所有高危变更或故障演练前必须确认整组`oe-q01-start`快照完整；异常时通过VMware快照回滚至`oe-q01-start`（实测3节点回滚并唤醒约30 s）。

### 6.2分步操作

**表6-1部署步骤与校验（按任务A→F顺序）**

| 步骤 | 操作与关键命令 | 校验命令 | 预期输出 |
| :--- | :--- | :--- | :--- |
| **1.基线（任务A）** | 配置静态`ifcfg-ens160`（`.21/.22/.41`）、`hostnamectl set-hostname`、写入`/etc/hosts`、配置`/etc/yum.repos.d/local.repo`并移走公网repo、建`ops`用户与sudo、禁`PermitRootLogin no`、配`firewalld`（放80/443/VRRP及53/123/源限3306）、配`chrony`、开SELinux布尔值 | `hostnamectl --static; dnf repolist enabled; chronyc tracking; sudo firewall-cmd --list-all; getenforce` | FQDN正确；仅`local-iso`/`local-packages`；偏差≤ 1 s；防火墙仅放必要端口；`Enforcing` |
| **2. DNS（任务B）** | 在`portal-db01`安装`bind`，编写`/etc/named.conf`、`/var/named/portal.edu.cn.zone`、`/var/named/lab.local.zone`、`/var/named/29.168.192.rev`，执行`named-checkconf`与`named-checkzone`，`systemctl enable --now named` | `dig www.portal-g29.portal.edu.cn A +noall +answer; dig -x 192.168.29.100 +noall +answer` | 正向返回`300 IN A 192.168.29.100`；反向返回`PTR www.portal-g29.portal.edu.cn.` |
| **3. Web（任务C）** | 在`lb01`/`lb02`安装`nginx php php-fpm php-mysqlnd rsync`，设PHP-FPM `user/group=nginx`与unix socket，Nginx显式绑定本机真实IP `:80`并去掉默认80块，放置`info.php`/`index.php`/`healthz.php`，执行`rsync -avz --delete /var/www/portal/ ops@portal-lb02:/var/www/portal/` | `systemctl is-active nginx php-fpm; find /var/www/portal -type f -exec md5sum {} \; \| sort \| md5sum; curl -s http://192.168.29.21/info.php` | 两台均`active`；聚合MD5同为`46e304ba86a539852279895a2bbe32e7`；`info.php`正确输出各自hostname与IP |
| **4. DB（任务D）** | 在`portal-db01`安装`mysql-server`，配置`/etc/my.cnf`，启动`mysqld`加固root/匿名账号/`test`库，建`portal_db.notices`表与5条数据，授权`'portal_app'@'192.168.29.%'`与`'portal_bak'@'localhost'`，演练`mysqldump`备份恢复 | `mysql -h 192.168.29.41 -u portal_app -p'***' portal_db -e "SELECT COUNT(*) FROM notices;"` | 两台Web直连均返回`5`；PHP页面显示`DB_STATUS: CONNECTED` |
| **5. LB/HA（任务E）** | 在`lb01`/`lb02`开启`net.ipv4.ip_nonlocal_bind=1`，配置`/etc/haproxy/haproxy.cfg`绑定`192.168.29.100:80`并轮询`.21:80`、`.22:80`（探针`/healthz.php`）；配置`keepalived.conf`（`VRID 51`, `prio 100/90`, `nopreempt`, `chk_haproxy.sh`）并启服务 | `ip addr show ens160 \| grep 29.100; for i in $(seq 1 20); do curl -s http://www.portal-g29.portal.edu.cn/info.php \| grep hostname; done` | 仅`lb01`持有VIP；20次请求10:10均衡（偏差0%） |
| **6.验收与演练（任务F）** | 整组拍`oe-q01-start`快照并回滚至该基线；逐跳验证6跳；停`lb01` `keepalived`并0.5 s循环`curl`计时；重启`keepalived`验`nopreempt`；拍`oe-q01-done` | `cat /tmp/failover_probe.log; arping -c 2 -I ens160 192.168.29.100` | VIP < 1 s漂移至`lb02`，中断`2.03 s`（≤ 30 s），无脑裂，恢复后不回切 |

### 6.3复现验证与回滚

- **快照回滚验证**：实测通过`vmrun -T ws revertToSnapshot <vmx> oe-q01-start`对3台虚拟机整组回滚并唤醒，耗时约30 s，恢复后全部服务、`chrony`、5条初始数据库记录及`portal-lb01`持有VIP状态均完整复原。
- **跨组复现记录**：【答辩互评环节由另一组同学按表6-1从快照环境复现后填写完成步骤数（6/6）并签字确认】。

---

## 7验证清单

**表7-1任务A–F验证清单（26项全自查）**

| 任务 | 编号 | 检查项 | 合格判据 | 结果 | 证据位置 |
| :---: | :---: | :--- | :--- | :---: | :--- |
| A | A1 | 主机名与IP符合命名与地址段规范 | ≥ 5类角色齐全，与实际环境一致 | ✓ | 表1-1、图1-3 |
| A | A2 | 拓扑图与合并方案完整 | 标注协议端口；合并后指标不降低有说明 | ✓ | 图1-1、表1-2 |
| A | A3 | 基线七项配置完成 | 每项有校验命令与结果 | ✓ | 表1-3、图1-3 |
| A | A4 | 时间偏差≤ 1 s且有`oe-q01-start`快照 | `chronyc tracking`与`date`同屏 | ✓ | 图1-2、表1-4、图1-4 |
| B | B1 | 正向区域含`www.portal-g29.portal.edu.cn` A记录 | `named-checkzone`通过 | ✓ | 表2-1、图2-1 |
| B | B2 | A记录指向VIP并给出论证 | 决策明确、理由成立 | ✓ | 2.3节 |
| B | B3 | 反向区域可对入口地址做PTR | `dig -x`返回正确FQDN | ✓ | 图2-1 |
| B | B4 | 客户端正反向验证通过 | 记录ANSWER段与TTL | ✓ | 表2-2、图2-1、图2-2 |
| C | C1 | 两节点Nginx与PHP-FPM正常 | `systemctl is-active`为`active` | ✓ | 表3-1、图3-1 |
| C | C2 | 站点内容同源 | 同步机制说明+聚合哈希一致 | ✓ | 3.2节、图3-1 |
| C | C3 | `info.php`输出三项信息 | `hostname`、`SERVER_ADDR`、PHP版本齐全 | ✓ | 表3-2、图3-1 |
| C | C4 | `fastcgi_pass`方式与理由清楚 | socket/TCP选择有依据 | ✓ | 3.1节 |
| D | D1 | MySQL初始化与安全加固完成 | root口令、匿名账号与test库已处理 | ✓ | 3.4节 |
| D | D2 | 应用账号最小权限且Host覆盖两台Web | `SHOW GRANTS`可见网段授权 | ✓ | 表3-3、图3-2 |
| D | D3 | PHP页面读到业务数据 | 页面数据与库中一致 | ✓ | 图3-2、图5-1 |
| D | D4 | 备份与误删恢复一致并记录耗时 | 恢复前后校验一致 | ✓ | 表3-4、图3-3 |
| E | E1 | upstream与反代配置正确 | 调度算法有取舍说明 | ✓ | 4.1节、表4-1 |
| E | E2 | 健康检查有效，无持续502 | 停一台Web后观察记录 | ✓ | 4.2节、图4-2 |
| E | E3 | Keepalived主备与脑裂防护到位 | 参数完整，VIP唯一持有 | ✓ | 表4-2、图4-1 |
| E | E4 | 20次请求分担偏差≤ 20% | 统计表与原始输出齐全 | ✓ | 表4-3、附件`E-01.txt` |
| F | F1 | 域名整链可访问 | 逐跳命令与输出齐全 | ✓ | 表5-1、图5-1 |
| F | F2 | VIP ≤ 30 s漂移且中断时长量化 | 计时表含$t_0$与恢复时刻 | ✓ | 表5-2、图5-2、附件`F-10.txt` |
| F | F3 | 切换后域名访问成功、无脑裂 | 双节点`ip addr`核对 | ✓ | 图5-2、附件`F-11.txt` |
| F | F4 | 恢复后的回切行为与影响已说明 | 与`nopreempt`配置一致 | ✓ | 5.3节、图5-2 |
| F | F5 | ≥ 250字诊断论证与最脆弱一跳 | 含本组证据，非泛论 | ✓ | 5.5节（635字）、5.6节 |
| H | H1 | `oe-q01-done`快照与环境一致性 | 快照清单与规划表一致 | ✓ | 表1-4、图1-4 |
| H | H2 | 证据规范与提交材料齐全 | 截图含主机名与时间戳，纯英文原图 | ✓ | 附录B、`evidence/`目录 |

---

## 8问题与反思

### 8.1问题记录（真实排错4条）

**表8-1问题与解决过程**

| 序号 | 现象 | 定位过程（命令/日志） | 根因 | 解决办法与耗时 |
| :---: | :--- | :--- | :--- | :--- |
| 1 | `lb01`/`lb02`启用SELinux重启后卡死，无法进入系统服务 | 观察控制台内核审计日志：`avc: denied { map } path="/etc/ld.so.cache" ... tcontext=system_u:object_r:unlabeled_t:s0 permissive=0` | 系统初始为`SELINUX=disabled`，磁盘全盘缺少SELinux安全标签，直接切`enforcing`导致`init_t`映射动态库缓存被拦 | 在GRUB启动行追加`enforcing=0`宽容启动一次完成`/.autorelabel`全盘打标后，正常重入`Enforcing`模式（耗时约3 min） |
| 2 | `portal-db01`离线安装`mysql-server`报错依赖冲突无法安装 | `dnf install mysql-server`报错：`requires (mysql-selinux if selinux-policy-targeted), but none of the providers can be installed` | `dnf download --resolve`在未安装`selinux-policy-targeted`的构建节点漏下了条件依赖包`mysql-selinux` | 补下载`mysql-selinux-1.0.10-1.oe2403sp3.noarch.rpm`加入`/opt/local-repo`，重新`createrepo_c`后离线安装一次通过（耗时约2 min） |
| 3 | 两台Web单测200 OK，但通过VIP访问HAProxy全部返回`503 Service Unavailable` | 查看HAProxy后端健康检查配置并直连`curl -w "%{time_total}" http://192.168.29.21/info.php`发现耗时超过3 s | 当时`portal-db01`尚未上线，`info.php`默认连接MySQL超时大于HAProxy的`timeout check 3s`，导致后端被健康检查判定全部DOWN | 在`info.php`增加`MYSQLI_OPT_CONNECT_TIMEOUT=1`，并拆分轻量`/healthz.php`供HAProxy探测，重载后立刻200 OK且1:1分摊（耗时约3 min） |
| 4 | 在关闭DHCP的`VMnet2`下，`portal-db01`临时添加的`192.168.29.41`过45秒自动丢失 | 宿主机`arp -a`与`ping`失联；排查原`/etc/sysconfig/network-scripts/ifcfg-ens160`发现为`BOOTPROTO=dhcp` | 无DHCP服务器时NetworkManager超时会定期重置网卡并清除手工`ip addr add`地址 | 写入持久化静态`ifcfg-ens160`（`BOOTPROTO=static`）并执行`nmcli con reload && nmcli con up ens160`永久生效（耗时约2 min） |

### 8.2体会与改进

通过本次从零构建并实测验证企业级高可用Web集群，我对“单独能通 ≠ 整链能通”形成了可落地的工程运维方法论。第一，排查顺序从过去的“各自看一眼`systemctl status`就当完成”彻底转变为“沿链路自下而上、逐跳签收契约”：先确认L2/L3互通与防火墙放行，再验DNS正反解与VIP唯一性，再逐跳核对反代、应用、同源哈希与数据库网段授权，任何一跳都以命令和日志行号为依据。第二，变更管理意识明显强化：在执行SELinux模式切换、模拟误删数据库和停Keepalived等高危演练前，必须先拍摄整组基线快照`oe-q01-start`，变更后立刻跑一次全链路回归验证。第三，将取证与可复现交付融入部署过程：通过脚本化固化配置、保留纯英文带时间戳原图与原始压测日志，使整个集群不仅自己跑得通，也能被他人按手册精准复现。

---

## 9挑战项（选做 · 已完整实施方向二）

### 9.1方向选择与方案设计

本组完整实施了**方向二：并发压测与容量评估**（同时保持已验收HTTP必做环境零破坏）：
- **压测工具与参数**：使用`httpd-tools`提供的`ab`（ApacheBench 2.3），从内网客户端`portal-db01`对业务入口域名发起**200并发、总计2000次动态PHP+MySQL请求**（`ab -n 2000 -c 200 http://www.portal-g29.portal.edu.cn/info.php`）；
- **观测指标**：吞吐量（Requests per second）、失败率（Failed requests）、响应时间分布（Mean / P50 / P95 / P99 / Max）以及两台后端Nginx访问日志的实际承接分摊比例。

*(注：方向一全站HTTPS方案亦已完成架构设计——在HAProxy `frontend`侧终结TLS，绑定`192.168.29.100:443 ssl crt /etc/haproxy/portal.pem`并配置80端口`redirect scheme https code 301`，后端仍走内网HTTP回源；为遵守任务书“不要为了加分破坏已验收的必做环境”提示，未覆盖原HTTP 80必做入口。)*

### 9.2实施记录与关键数据

**表9-1挑战项（方向二：200并发压测）结果记录（原始输出见附件`evidence/G-01_ab200.txt`）**

| 方向 | 指标 | 实测结果 | 判定/说明 |
| :--- | :--- | :--- | :--- |
| 并发压测 | 并发数/总请求数 | `200并发` / `2000次请求`（总耗时`1.340 s`） | 动态请求均穿透DNS→VIP→HAProxy→Nginx+PHP-FPM→MySQL 8.0 |
| 并发压测 | 吞吐量（RPS） | **`1492.29 req/s`** | 集群双节点并发吞吐表现强劲 |
| 并发压测 | 成功率/失败请求数 | **`100.00%`**（`Failed requests: 0`） | 200并发下零丢包、零5xx错误 |
| 并发压测 | 响应时间（P50 / P95 / P99 / Max） | `P50 = 133 ms` / **`P95 = 240 ms`** / `P99 = 265 ms` / `Max = 279 ms` | 延迟分布平滑，无长尾雪崩 |
| 并发压测 | 两台Web实测分摊 | `portal-lb01: 1000`（50.00%） / `portal-lb02: 1000`（50.00%） | 高并发下轮询偏差率**0.00%** |

**瓶颈判断与优化建议**：从连接时间分布看，`Connect`平均仅4 ms，而`Waiting`（后端处理等待）平均122 ms（占总耗时95%），说明200并发下的主要瓶颈位于**PHP-FPM进程池与每次请求新建短连接访问MySQL 8.0的开销**。后续优化建议：① 开启PHP `opcache`字节码缓存并适当调大PHP-FPM `pm.max_children`（结合2 GB内存控制在40–60）；② 引入Redis缓存首页公告热点查询，降低动态请求对MySQL 3306的穿透压力；③ 启用MySQL持久连接或连接池减少TCP建连开销。

![图9-1 200并发压测原始输出](../evidence/fig9-1_ab_benchmark_200c.png)

**图9-1任务G方向二200并发`ab`压测原始输出与双节点分摊统计**

---

## 附录B提交材料清单

| # | 材料类别 | 实际文件位置 | 状态 |
| :---: | :--- | :--- | :---: |
| 1 | 综合技术报告（Markdown） | `docs/Q01-openEuler-HA-Web-Cluster-Report.md` | ✅ 已生成 |
| 2 | 纯英文原截图（共13张PNG） | `evidence/fig1-2_chrony_date.png` ～ `fig9-1_ab_benchmark_200c.png` | ✅ 已生成 |
| 3 | 原始验证与压测附件（TXT） | `evidence/`下`E-01.txt`、`F-01.txt`、`F-02.txt`、`F-10.txt`、`F-11.txt`、`G-01_ab200.txt` | ✅ 已生成 |
| 4 | 实机关键配置文件备份（9份） | `configs/`（`named.conf`、`portal.edu.cn.zone`、`29.168.192.rev`、`haproxy.cfg`、`keepalived-lb01/02.conf`、`nginx-portal-lb01/02.conf`、`my.cnf`） | ✅ 已生成 |
| 5 | VMware整组基线与收尾快照 | 3台虚拟机均已留存`oe-q01-start`与`oe-q01-done`快照 | ✅ 已拍摄 |
