# openEuler Enterprise HA Web Cluster (3-Node Merged Architecture)

基于 **openEuler 24.03 LTS SP3 (`x86_64`)** 构建的企业级高可用 Web 集群一体化部署、全链路验证与自动化运维脚本仓库。

## 架构总览

通过 3 台虚拟机（每台 2 GB 内存、2 vCPU，总计 6 GB）在 `VMnet2 Host-Only (192.168.29.0/24)` 纯内网离线环境下实现完整高可用链路，且确保 **LB 主备** 与 **Web 双节点** 物理跨机分布、进程与端口完全解耦：

```text
Client (192.168.29.1 / .41)
  │  DNS Query (UDP/TCP 53)
  ▼
DNS + MySQL 8.0 + NTP (portal-db01.lab.local | 192.168.29.41)
  │  A Record -> VIP 192.168.29.100 (TTL 300)
  ▼
VIP Entry (192.168.29.100:80 | Keepalived VRRP VRID 51, nopreempt)
  │
  ▼
HAProxy 3.0 (Round-Robin + /healthz.php Active Check)
  ├──▶ Web 1: portal-lb01.lab.local (192.168.29.21:80 | Nginx 1.24 + PHP-FPM 8.3)
  └──▶ Web 2: portal-lb02.lab.local (192.168.29.22:80 | Nginx 1.24 + PHP-FPM 8.3)
         │  rsync /var/www/portal (MD5 consistent)
         ▼
       MySQL 8.0.46 (192.168.29.41:3306 | Least-Privilege 'portal_app'@'192.168.29.%')
```

![Cluster Topology](evidence/fig1-1_topology.png)

## 核心实测指标

| 验证项 | 目标标准 | 实机实测结果 |
| :--- | :--- | :--- |
| 内网时间同步 (`chrony`) | 偏差 ≤ 1 s | `0.000038 s` / `0.000126 s` (`Leap status: Normal`) |
| 正/反向 DNS 解析 (`BIND 9`) | A 记录指向 VIP，PTR 互证 | `www.portal-g29.portal.edu.cn → 192.168.29.100` (TTL 300) |
| 双节点站点同源 (`rsync`) | 目录聚合 MD5 一致 | `46e304ba86a539852279895a2bbe32e7`（完全一致） |
| 20 次请求分摊 (`HAProxy`) | 轮询偏差 ≤ 20% | `10 : 10`（偏差率 **0.0%**），停 Web2 后 20/20 全 200（0 次 502） |
| 主备故障切换 (`Keepalived`) | VIP 漂移与中断 ≤ 30 s、无脑裂 | VIP 漂移 **0.98 s**，业务中断 **2.03 s**，`nopreempt` 无二次抖动 |
| 数据库备份与恢复 (`MySQL 8.0`) | 误删后恢复数据 100% 一致 | `mysqldump` **62 ms**，恢复 **38 ms**，恢复前后 5 行完全一致 |
| 200 并发压测 (`ab -n 2000 -c 200`) | 高并发稳定性与负载均衡 | **RPS 1492.29 req/s**，**0 失败 (100%)**，**P95 = 240 ms**，分摊 `1000 : 1000` |

## 仓库目录结构

```text
openEuler-HA-Web-Cluster/
├── README.md                                        # 项目总览
├── docs/
│   ├── VMWARE_SETUP.md                              # VMware 3 节点虚拟化规格、VMnet2 组网与复现避坑指南
│   ├── Q01-openEuler-HA-Web-Cluster-Report.md       # 完整 9 章技术与验证报告（Markdown 版）
│   └── Q01-openEuler-HA-Web-Cluster-Report.pdf      # 完整技术与验证报告（PDF 脱敏版）
├── scripts/                                         # 全套自动化离线部署与配置脚本
│   ├── 01_build_local_repo.sh                       # 离线本地 YUM 源制作（377 个 RPM 包）
│   ├── 02_setup_node_offline.sh                     # 纯离线安装、主机名、ops 运维账号、静态网卡预配置
│   ├── 03_configure_baseline.sh                     # firewalld 最小权限/VRRP、chrony、SELinux、SSHD 加固
│   ├── 04_configure_dns.sh                          # BIND 9 正/反向解析区域与校验部署
│   ├── 05_configure_web.sh                          # Nginx（绑定真实 IP 防 80 冲突）+ PHP-FPM Unix Socket
│   ├── 06_configure_mysql.sh                        # MySQL 8.0 初始化、加固、业务表与最小权限授权
│   └── 07_configure_lb_ha.sh                        # HAProxy 3.0 主动健康检查 + Keepalived VRRP 非抢占
├── web/                                             # PHP 8.3 动态站点与健康探针代码
│   ├── index.php                                    # 门户公告展示页（实时查询 MySQL 8.0）
│   ├── info.php                                     # 后端节点识别与连通性检测页
│   └── healthz.php                                  # 独立轻量健康检查探针（供 HAProxy 调用）
├── configs/                                         # 9 份实机关键配置文件（敏感口令已占位脱敏）
│   ├── named.conf / portal.edu.cn.zone / 29.168.192.rev
│   ├── haproxy.cfg / keepalived-lb01.conf / keepalived-lb02.conf
│   └── nginx-portal-lb01.conf / nginx-portal-lb02.conf / my.cnf
└── evidence/                                        # 14 张纯英文实机原图（含时间戳）+ 6 份原始实测日志
    ├── fig1-1_topology.png ~ fig9-1_ab_benchmark_200c.png
    └── E-01.txt, F-01.txt, F-02.txt, F-10.txt, F-11.txt, G-01_ab200.txt
```

## 安全与使用说明

- 仓库内所有部署脚本、PHP 代码及配置文件中的数据库口令、运维口令及 VRRP 认证密钥均已替换为 `<..._PASSWORD>` / `<VRRP_AUTH_PASS>` 占位符，复用部署前请按实际环境替换。
- 如需从零搭建 3 台虚拟机底座与 `VMnet2` 纯内网环境，请先阅读 [VMware 虚拟机与组网复现指南](docs/VMWARE_SETUP.md)。
- 详细部署步骤、故障排查记录与全链路验证数据请阅读 [技术实操报告](docs/Q01-openEuler-HA-Web-Cluster-Report.md)。
