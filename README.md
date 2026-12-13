# AmneziaWG Enhanced · Linux 内核模块

AmneziaWG Enhanced（AWGE）基于 [AmneziaWG](https://github.com/amnezia-vpn/amneziawg-linux-kernel-module)，用于两台 Linux 路由器之间的加密链路。每个 `awge` 接口最多配置一个 peer。接口按 Linux 协议号承载三层报文，包括 IPv4、IPv6 和 MPLS。

软件版本为 `1.0.0`，**两端都要使用 AWGE 协议 v2**。握手标识已改为 `AWGE v2`，与原版 WireGuard、AmneziaWG 不互通。模块名、网络设备类型和 Generic Netlink 家族名都是 `awge`，可与原版 WireGuard 共存。配套命令和配置示例见 [amneziawg-enhanced-tools](https://github.com/pppwaw/amneziawg-enhanced-tools)。

## Table of contents

- [Installation](#installation)
  - [Debian](#debian)
- [Manual build](#manual-build)
- [Configuration](#configuration)
  - [两节点 MPLS 示例](#两节点-mpls-示例)
  - [报文格式与 MTU](#报文格式与-mtu)
- [集成测试](#集成测试)
- [Troubleshooting](#troubleshooting)
- [License](#license)

## Installation

### Debian

将同一版本的两个包放在当前目录。以下命令适用于 Debian 13 amd64，DKMS 会在目标机上为有匹配头文件的内核编译模块。

```sh
sudo apt install "linux-headers-$(uname -r)" ./awge-dkms_1.0.0-2_all.deb ./awge-tools_1.0.0-2_amd64.deb
sudo modprobe awge
sudo dkms status -m awge
awge --version
```

从 `1.0.0-1` 升级时请在两端更新。正在运行的旧模块仍按原协议列表和源地址规则收包。请在维护窗口重启，或停用全部 AWGE 接口后重新加载模块。

如果需要自行构建，在本仓库根目录执行以下命令，生成的 `awge-dkms` 包位于上一级目录。工具包在配套仓库构建。

```sh
sudo apt install build-essential debhelper dh-dkms
dpkg-buildpackage -b -us -uc
```

## Manual build

You may need to install kernel headers and/or build essentials packages before running following steps.

1. In Terminal:
    ```shell
    git clone https://github.com/pppwaw/amneziawg-enhanced-linux-kernel-module.git
    cd amneziawg-enhanced-linux-kernel-module/src
    ```

2. Now perform build and installation:
    ```shell
    make
    sudo make install
    ```

    Or on a capable system you may want to use DKMS for this:
    ```shell
    sudo make dkms-install
    sudo dkms add -m awge -v 1.0.0
    sudo dkms build -m awge -v 1.0.0
    sudo dkms install -m awge -v 1.0.0
    ```

也可传入 `KERNELDIR=/path/to/kernel/build` 指定内核构建目录。

## Configuration

两端的 `S1` 至 `S4` 和 `H1` 至 `H4` 需要匹配。`Jc`、`Jmin`、`Jmax` 可在每端独立设置。以下是上游建议值，实际报文大小还要计入外层 IP、UDP 和前缀开销。

- Jc — 1 ≤ Jc ≤ 128; recommended range is from 4 to 12 inclusive
- Jmin — recommended value is 8
- Jmax — must be at least Jmin, recommended value is 80
- S1/S2 — handshake prefixes, recommended range is from 15 to 150 bytes
- S3/S4 — cookie and transport prefixes in bytes. The default is zero.
- H1/H2/H3/H4 — must be unique among each other; recommended range is from 5 to 2147483647 inclusive

### 转发规则

- 发送时由 Linux 路由选择接口，接口将报文发给唯一的 peer。收到已认证的报文后可以更新对端地址和端口。
- 接收端完成认证、防重放和封装长度检查后，恢复 `skb->protocol` 和原始载荷，交给 Linux。AWGE 不限制内层协议号，也不解析 MPLS 标签栈。协议能否在本机处理或转发取决于内核、路由和接口配置。接口不添加以太网帧头。
- **已认证的 peer 可以发送任意源地址的报文。** `AllowedIPs` 只供 `awge-quick` 推导路由，留空或设置 `Table = off` 都不影响收发权限。如需限制流量，请在 Linux 侧配置过滤规则。

### 两节点 MPLS 示例

先按[工具仓库的示例](https://github.com/pppwaw/amneziawg-enhanced-tools#配置点对点链路)建立 `awge0`，A 和 B 的隧道地址分别为 `10.0.1.1/30` 和 `10.0.1.2/30`。以下示例假定地址和标签尚未占用。

两端加载 MPLS 模块，确保标签表至少有 201 项，再允许该接口接收标签。

```sh
sudo modprobe mpls_router
sudo modprobe mpls_iptunnel
[ "$(sysctl -n net.mpls.platform_labels)" -ge 201 ] || sudo sysctl -w net.mpls.platform_labels=201
sudo sysctl -w net.mpls.conf.awge0.input=1
```

A 发出标签 100，接收标签 200。

```sh
sudo ip addr add 192.0.2.1/32 dev lo
sudo ip -f mpls route add 200 dev lo
sudo ip route add 192.0.2.2/32 encap mpls 100 via 10.0.1.2 dev awge0 src 192.0.2.1
```

B 发出标签 200，接收标签 100。

```sh
sudo ip addr add 192.0.2.2/32 dev lo
sudo ip -f mpls route add 100 dev lo
sudo ip route add 192.0.2.1/32 encap mpls 200 via 10.0.1.1 dev awge0 src 192.0.2.2
```

在 A 上运行 `ping -M do -s 1372 -c 3 192.0.2.2` 测试 1400 字节的 IPv4 报文。这些路由、地址和 sysctl 设置仅在本次配置期间有效。

### 报文格式与 MTU

沿用 AWG 的 H4 传输消息。每个非空数据报文的加密明文由以下字段组成。两个 16 位字段均采用网络字节序。

| 字段 | 长度 | 含义 |
| --- | --- | --- |
| Protocol | 2 字节 | Linux `skb->protocol` 原值，包含 EtherType 和 `0x00xx` 等 Linux 协议号 |
| Length | 2 字节 | 原始载荷长度，包含所有 MPLS 标签，不含这 4 字节和填充 |
| Payload | Length 字节 | 该协议的完整三层报文 |
| Padding | 可变 | 零填充。默认按 16 字节对齐，受接口 MTU 限制 |

Keepalive 没有这 4 字节头，明文为空或全零。非空数据的 `Length` 必须大于零且不超过剩余明文长度。接收端据此去掉填充。

按外层 IPv6 计算，预留 40 字节 IPv6、8 字节 UDP、16 字节传输头、16 字节认证标签和 4 字节 AWGE 头。另需计入 `S4` 前缀。下表按路径 MTU 1500、无其他外层封装计算。

| S4 | 接口 MTU | 1400 字节 IP 报文可带的 MPLS 标签 |
| --- | --- | --- |
| 0 | 1416 | 4 层 |
| 8 | 1408 | 2 层 |
| 16 | 1400 | 0 层 |

`awge-quick` 自动设置 `接口 MTU = 外层 MTU - 84 - S4`。手动设置时需自行计入前缀和路径限制。每层标签占用 4 字节接口 MTU，Linux 的 `encap mpls` 路由会预留这部分空间，避免在路由上再扣一次。

## 集成测试

在已安装两个包、加载 AWGE 和 MPLS 模块的测试机上，安装 `iproute2`、`procps`、`iputils-ping` 和 Python 3.12 或更高版本后运行 `sudo make -C src test`。[脚本](src/tests/awge-netns.sh) 创建三个临时网络命名空间，验证单 peer 限制、地址漫游、空或不匹配的 `AllowedIPs` 下的 IPv4/IPv6 收发、其他协议的载荷透传、标签交换以及四层标签下的 1400 字节边界，退出时清理测试资源。

## Troubleshooting

> [!TIP]
> Please check [Ubuntu Server documentation](https://documentation.ubuntu.com/server/how-to/wireguard-vpn/troubleshooting) for more troubleshooting steps.

### Enable debug logging

To get more details, you can enable the dynamic debug feature for the module:

```shell
echo "module awge +p" | sudo tee /sys/kernel/debug/dynamic_debug/control
```

This will log messages to dmesg, which can be watched live with:
```shell
dmesg -wT
```

## License

This project is released under the [GPLv2](COPYING).
