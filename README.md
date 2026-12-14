# AmneziaWG Enhanced · Linux kernel module

AmneziaWG Enhanced (AWGE) creates an encrypted point-to-point link between two Linux routers. Based on [AmneziaWG](https://github.com/amnezia-vpn/amneziawg-linux-kernel-module), it carries IPv4, IPv6, MPLS and other Layer 3 traffic while preserving each packet's Linux protocol identifier. Each `awge` interface supports at most one peer.

Release `1.0.0` requires **AWGE protocol v2 on both ends**. The `AWGE v2` handshake identifier makes the protocol incompatible with standard WireGuard and AmneziaWG. The kernel module, network device type and Generic Netlink family all use the name `awge`, so AWGE can run alongside WireGuard. See [amneziawg-enhanced-tools](https://github.com/pppwaw/amneziawg-enhanced-tools) for the command-line tools and configuration examples.

## Table of contents

- [Installation](#installation)
  - [Debian](#debian)
- [Manual build](#manual-build)
- [CI and releases](#ci-and-releases)
- [Configuration](#configuration)
  - [Forwarding rules](#forwarding-rules)
  - [Two-node MPLS example](#two-node-mpls-example)
  - [Packet format and MTU](#packet-format-and-mtu)
- [Integration tests](#integration-tests)
- [Troubleshooting](#troubleshooting)
- [License](#license)

## Installation

### Debian

Download matching versions of [awge-dkms](https://github.com/pppwaw/amneziawg-enhanced-linux-kernel-module/releases/tag/v1.0.0) and [awge-tools](https://github.com/pppwaw/amneziawg-enhanced-tools/releases/tag/v1.0.0) to the same directory. On Debian 13 amd64, run the following commands from that directory. DKMS builds the module on the target system for kernels with matching headers installed.

```sh
sudo apt install "linux-headers-$(uname -r)" ./awge-dkms_1.0.0-2_all.deb ./awge-tools_1.0.0-2_amd64.deb
sudo modprobe awge
sudo dkms status -m awge
awge --version
```

When upgrading from `1.0.0-1`, update both ends. The old module continues to enforce its protocol and source address filters while loaded. During a maintenance window, reboot or bring down all AWGE interfaces and reload the module.

To build the `awge-dkms` package yourself, run the following commands from the repository root. The package appears in the parent directory. Build `awge-tools` separately in the tools repository.

```sh
sudo apt install build-essential debhelper dh-dkms
dpkg-buildpackage -b -us -uc
```

## Manual build

Install the kernel headers and build tools for your system before you begin.

1. Clone the repository and open the module source directory.
    ```shell
    git clone https://github.com/pppwaw/amneziawg-enhanced-linux-kernel-module.git
    cd amneziawg-enhanced-linux-kernel-module/src
    ```

2. Build and install the module.
    ```shell
    make
    sudo make install
    ```

    If you use DKMS, run these commands instead.
    ```shell
    sudo make dkms-install
    sudo dkms add -m awge -v 1.0.0
    sudo dkms build -m awge -v 1.0.0
    sudo dkms install -m awge -v 1.0.0
    ```

To specify the kernel build directory, pass `KERNELDIR=/path/to/kernel/build` to `make`.

## CI and releases

The [Packages workflow](.github/workflows/packages.yml) builds `awge-dkms`
on Debian 13 and compiles the packaged module against Debian's amd64 headers.
Branch pushes, pull requests and manual runs only upload Actions artifacts.

Pushing a **new** tag matching the upstream or full Debian version in
`debian/changelog` publishes the tested `.deb` and its `.sha256` file to
[GitHub Releases](https://github.com/pppwaw/amneziawg-enhanced-linux-kernel-module/releases).
For example, version `1.0.0-2` accepts `v1.0.0` or `v1.0.0-2`.
Use a new Debian revision for a packaging update. Existing releases are
left intact. Run `sha256sum -c awge-dkms_*.deb.sha256` alongside the download.

## Configuration

Use matching values for `S1` through `S4` and `H1` through `H4` on both ends. You can set `Jc`, `Jmin` and `Jmax` independently on each end. The recommendations below come from upstream AmneziaWG. Include the outer IP header, UDP header and any prefix when calculating packet size.

- `Jc` can range from 1 to 128. The recommended range is 4 to 12.
- The recommended value for `Jmin` is 8.
- `Jmax` must be at least `Jmin`. The recommended value is 80.
- `S1` and `S2` set the handshake prefix lengths. The recommended range is 15 to 150 bytes.
- `S3` and `S4` set the cookie and transport prefix lengths in bytes. Both default to zero.
- `H1` through `H4` must be distinct. The recommended range is 5 to 2147483647.

### Forwarding rules

- Linux routing selects the outgoing interface. The interface sends the packet to its only peer. AWGE can update the peer's address and port when it receives an authenticated packet.
- AWGE authenticates incoming packets, rejects replays and checks the payload length. It then restores `skb->protocol` and passes the original payload to Linux. AWGE accepts all inner protocol identifiers, does not parse the MPLS label stack and adds no Ethernet header. The kernel, routes and interface settings determine which protocols Linux can process or forward.
- **An authenticated peer can send packets with any source address.** Only `awge-quick` uses `AllowedIPs` to derive routes. Leaving it empty or setting `Table = off` does not change which packets AWGE accepts or sends. Configure filtering rules on Linux if you need to restrict traffic.

### Two-node MPLS example

Follow the [point-to-point configuration example](https://github.com/pppwaw/amneziawg-enhanced-tools#point-to-point-configuration) to set up `awge0` with tunnel addresses `10.0.1.1/30` on A and `10.0.1.2/30` on B. This example assumes the addresses and labels are available.

On both routers, load the MPLS modules, make sure the label table has at least 201 entries and enable MPLS input on `awge0`.

```sh
sudo modprobe mpls_router
sudo modprobe mpls_iptunnel
[ "$(sysctl -n net.mpls.platform_labels)" -ge 201 ] || sudo sysctl -w net.mpls.platform_labels=201
sudo sysctl -w net.mpls.conf.awge0.input=1
```

Router A sends label 100 and receives label 200.

```sh
sudo ip addr add 192.0.2.1/32 dev lo
sudo ip -f mpls route add 200 dev lo
sudo ip route add 192.0.2.2/32 encap mpls 100 via 10.0.1.2 dev awge0 src 192.0.2.1
```

Router B sends label 200 and receives label 100.

```sh
sudo ip addr add 192.0.2.2/32 dev lo
sudo ip -f mpls route add 100 dev lo
sudo ip route add 192.0.2.1/32 encap mpls 200 via 10.0.1.1 dev awge0 src 192.0.2.2
```

Run `ping -M do -s 1372 -c 3 192.0.2.2` on A to test 1400-byte IPv4 packets. These routes, addresses and sysctl settings do not persist across reboots.

### Packet format and MTU

AWGE uses the AmneziaWG H4 transport message. Before encryption, each data packet contains the following fields. Both 16-bit fields use network byte order.

| Field | Size | Description |
| --- | --- | --- |
| Protocol | 2 bytes | Original Linux `skb->protocol` value, including EtherTypes and Linux protocol identifiers such as `0x00xx` |
| Length | 2 bytes | Original payload length, including all MPLS labels but excluding the 4-byte AWGE header and padding |
| Payload | `Length` bytes | Complete Layer 3 packet for the specified protocol |
| Padding | Variable | Zero-filled padding. By default, AWGE aligns the plaintext to a 16-byte boundary when the interface MTU permits. |

Keepalives omit the 4-byte header. Their plaintext is empty or consists entirely of zero bytes. For data packets, `Length` must be greater than zero and must not exceed the number of plaintext bytes after the header. The receiver uses `Length` to remove padding.

With an IPv6 outer header, AWGE reserves 84 bytes for IPv6 (40), UDP (8), the transport header (16), the authentication tag (16) and the AWGE header (4). The `S4` prefix adds to this overhead. The table assumes a path MTU of 1500 and no additional encapsulation.

| S4 (bytes) | Interface MTU | Maximum MPLS labels for a 1400-byte IP packet |
| --- | --- | --- |
| 0 | 1416 | 4 |
| 8 | 1408 | 2 |
| 16 | 1400 | 0 |

`awge-quick` sets the interface MTU to `outer MTU - 84 - S4`. If you set the MTU manually, account for the prefix and the path MTU. Each MPLS label takes 4 bytes. Linux `encap mpls` routes already reserve that space, so avoid subtracting it again from the route MTU.

## Integration tests

On a test host, install both AWGE packages, load the AWGE and MPLS modules and install `iproute2`, `procps`, `iputils-ping` and Python 3.12 or later. Run `sudo make -C src test` from the repository root.

The [test script](src/tests/awge-netns.sh) creates three temporary network namespaces and removes them on exit. It checks the single-peer limit, endpoint roaming, IPv4 and IPv6 traffic with empty or nonmatching `AllowedIPs`, payload preservation for other protocols, MPLS label swapping and the 1400-byte IP packet limit with four labels.

## Troubleshooting

> [!TIP]
> Please check [Ubuntu Server documentation](https://documentation.ubuntu.com/server/how-to/wireguard-vpn/troubleshooting) for more troubleshooting steps.

### Enable debug logging

Enable dynamic debugging for the module to see more details.

```shell
echo "module awge +p" | sudo tee /sys/kernel/debug/dynamic_debug/control
```

Follow the kernel log in real time.

```shell
dmesg -wT
```

## License

This project is released under the [GPLv2](COPYING).
