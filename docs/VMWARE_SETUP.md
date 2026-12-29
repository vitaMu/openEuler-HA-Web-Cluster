# VMware Workstation 3 节点虚拟化环境与组网复现指南

本文档用于在不上传大型磁盘镜像（`.vmdk`）及含宿主机路径/硬件特征的配置文件（`.vmx`）的前提下，指导在 **VMware Workstation Pro / Player** 中快速复现本项目的 3 节点纯内网离线高可用集群底座。

---

## 1. 虚拟网络配置（VMnet2 Host-Only）

为避免干扰宿主机已有的默认 `VMnet8 (NAT)`，同时满足“纯内网离线、无公网依赖”的安全隔离要求，在 VMware **编辑 → 虚拟网络编辑器（Virtual Network Editor）** 中新建独立网卡 `VMnet2`：

| 配置项 | 推荐值 | 说明 |
| :--- | :--- | :--- |
| 网络名称 | `VMnet2` | 独立子网，避免与默认 `VMnet1` / `VMnet8` 冲突 |
| 网络模式 | **仅主机模式（Host-Only）** | 纯内网隔离，阻断外网访问，同时支持宿主机 SSH 管理与压测 |
| 将主机虚拟适配器连接到此网络 | **勾选** | 宿主机自动获得 `192.168.29.1/24` 作为内网管理入口 |
| 使用本地 DHCP 服务 | **取消勾选** | 全部节点采用固定静态 IP，避免地址漂移 |
| 子网 IP / 子网掩码 | `192.168.29.0` / `255.255.255.0` | 与项目 `192.168.29.0/24` 规划一致 |

---

## 2. 3 台虚拟机硬件规格与网络规划

面向 16 GB 物理内存宿主机，集群采用 **3 节点双重合并方案**（总计分配 6 GB 内存，无图形界面 Minimal 安装），并保证 **LB 主备** 与 **Web 双节点** 跨机物理隔离：

| VM 名称 | 主机名（FQDN） | 静态 IP (`ens160`) | 硬件配置（CPU / RAM / Disk） | 承载角色与端口解耦方式 |
| :--- | :--- | :--- | :--- | :--- |
| `portal-lb01` | `portal-lb01.lab.local` | `192.168.29.21/24` | 2 vCPU / 2 GB / 40 GB (NVMe/SCSI) | Keepalived (`BACKUP`, 优先级 100, `nopreempt`) + HAProxy 3.0（仅绑定 VIP `192.168.29.100:80`）+ Nginx 1.24 / PHP-FPM 8.3（仅绑定 `192.168.29.21:80` 与 `127.0.0.1:80`） |
| `portal-lb02` | `portal-lb02.lab.local` | `192.168.29.22/24` | 2 vCPU / 2 GB / 40 GB (NVMe/SCSI) | Keepalived (`BACKUP`, 优先级 90, `nopreempt`) + HAProxy 3.0（仅绑定 VIP `192.168.29.100:80`）+ Nginx 1.24 / PHP-FPM 8.3（仅绑定 `192.168.29.22:80` 与 `127.0.0.1:80`） |
| `portal-db01` | `portal-db01.lab.local` | `192.168.29.41/24` | 2 vCPU / 2 GB / 40 GB (NVMe/SCSI) | MySQL 8.0.46 (`3306/tcp`，仅放行 `.21/.22/.1`) + BIND 9.18 (`53/tcp+udp`) + `chronyd` 内网 NTP 源 |

- **操作系统镜像**：`openEuler-24.03-LTS-SP3-x86_64-dvd.iso`（Minimal Install）。
- **虚拟网卡统一设置**：单网卡、自定义特定虚拟网络 `VMnet2`，勾选 **启动时连接**。
- **高可用 VIP**：`192.168.29.100/24`（由 Keepalived VRRP VRID `51` 维护，通过 `net.ipv4.ip_nonlocal_bind = 1` 解耦 HAProxy 与 Nginx 对 `80` 端口的绑定）。

---

## 3. 离线仓库准备与网卡切换流程

标准 DVD ISO 默认不包含 `haproxy`、`mysql-server`、`php-fpm` 等扩展包，建议按以下两阶段完成离线化：

1. **阶段一（临时借 NAT 拉齐离线仓库）**
   - 仅将一台准备节点临时切换至 `VMnet8 (NAT)` 联网，执行 [`scripts/01_build_local_repo.sh`](../scripts/01_build_local_repo.sh) 下载全部依赖（共 377 个 RPM 包，注意显式包含条件依赖 `mysql-selinux`），通过 `createrepo_c` 生成 `/opt/local-repo` 并打包分发至三台节点。
2. **阶段二（切回 VMnet2 纯内网离线部署）**
   - 在 VMware 虚拟机设置中将三台节点的网络适配器全部切换为 **自定义：`VMnet2`**，彻底断开外网。
   - 按顺序执行 [`scripts/02_setup_node_offline.sh`](../scripts/02_setup_node_offline.sh) 至 [`scripts/07_configure_lb_ha.sh`](../scripts/07_configure_lb_ha.sh)（执行前请先替换脚本中的 `<..._PASSWORD>` 与 `<VRRP_AUTH_PASS>` 占位符）。

---

## 4. 克隆与系统初始化避坑清单

1. **克隆后必须重生成 MAC 地址与 `machine-id`**
   - 若通过克隆模板机创建 3 个节点，请在 VMware **虚拟机设置 → 网络适配器 → 高级 → 生成** 处为每台机生成唯一 MAC 地址，防止同一二层广播域内 VRRP/ARP 异常冲突；进入系统后确认 `/etc/machine-id` 互不相同。
2. **无 DHCP 环境必须配置静态网卡**
   - `VMnet2` 关闭 DHCP 后，若网卡仍为 `BOOTPROTO=dhcp`，手动用 `ip addr add` 绑定的临时地址会在约 45 秒后因 NetworkManager DHCP 超时被清空。务必写入 `BOOTPROTO=static`（`ONBOOT=yes`）的静态配置文件并通过 `nmcli con reload && nmcli con up ens160` 生效。
3. **SELinux 由 `disabled` 开启为 `enforcing` 的打标重启顺序**
   - 若基础镜像初始状态为 `SELINUX=disabled`，直接修改为 `SELINUX=enforcing` 并 `touch /.autorelabel` 重启，可能导致内核以 `unlabeled_t` 拒绝 `/etc/ld.so.cache` 映射而卡在服务启动循环。
   - **正确做法**：先设置 `SELINUX=permissive` + `touch /.autorelabel` 重启完成一次全盘打标（或在 GRUB 菜单按 `e` 在 `linux` 启动行末追加 `enforcing=0` 引导完成打标），成功进入系统后再改为 `SELINUX=enforcing` 并重启验证 `getenforce` 输出 `Enforcing`。

---

## 5. VMware 快照规范

为保证故障切换与压测实验可重复复现，建议在以下两个里程碑对 **3 台虚拟机同步拍摄整组快照**：

- **`oe-q01-start`**：全部基础安全基线、DNS、Web、MySQL、HAProxy 与 Keepalived 联调就绪后，在执行任何故障注入（停 Web、停 LB、数据库误删演练）之前拍摄。
- **`oe-q01-done`**：全部功能验证、故障自愈及并发压测收尾且集群恢复健康后拍摄，作为最终交付基线。
