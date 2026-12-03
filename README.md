# Network Security Lab: Segmented Enterprise Network with Firewalls, VPNs, IDS/IPS, and NAC

A four-phase team lab where we designed, built, and secured the network of a fictional finance company ("PFvyOS") after a simulated breach. We split it into two isolated networks, connected remote offices with seven VPNs, added intrusion detection and prevention, and put network access control on the wired ports.

All infrastructure ran as virtual machines on a Nutanix cluster, with EVE-NG for switch emulation.

> **Note:** Public IP addresses in this write-up have been replaced with RFC 5737 documentation addresses (`203.0.113.0/24`, `198.51.100.0/24`). Credentials, pre-shared keys, and certificates have been removed.

---

## Architecture

```mermaid
flowchart TB
    NET(["Public network<br/>203.0.113.0/24"])

    subgraph BANK["Bank network (pfSense)"]
        PF["pfSense firewall<br/>WAN 203.0.113.6"]
        DMZ1["DMZ: Alma Linux<br/>HTTP / FTP<br/>192.168.1.10<br/>(1:1 NAT to 203.0.113.5)"]
        DC25["Windows Server 2025<br/>domain controller<br/>192.168.3.10"]
        PFN["PacketFence NAC<br/>192.168.3.20"]
        PF --- DMZ1
        PF --- DC25
        PF --- PFN
    end

    subgraph FIN["Finance network (VyOS)"]
        VY["VyOS firewall<br/>WAN 203.0.113.4"]
        DMZ2["DMZ: Alma Linux<br/>HTTP / FTP / TFTP<br/>172.18.3.10"]
        DC22["Windows Server 2022<br/>NPS / RADIUS<br/>192.168.2.10"]
        VY --- DMZ2
        VY --- DC22
    end

    NY["New York office<br/>pfSense2"]
    AZ["Arizona office<br/>VyOS2"]

    NET --- PF
    NET --- VY
    PF <-. "IPsec IKEv2" .-> NY
    VY <-. "WireGuard" .-> AZ
    PF <-. "OpenVPN (SSL/TLS)" .-> VY
```

## Tools and technologies

**Firewalls and routing:** pfSense, VyOS (zone-based firewall), 1:1 NAT
**VPN:** IPsec IKEv2, WireGuard, OpenVPN, L2TP/IPsec, internal PKI / X.509 certificates
**Authentication:** Windows Server NPS (RADIUS), Active Directory, LDAP, 802.1X, EAP-MSCHAPv2
**Detection:** Suricata (IDS and IPS modes), Metasploit, Kali Linux, Metasploitable 3
**NAC:** PacketFence, Aruba AOS-CX (virtual), pfSense captive portal
**Platforms:** Nutanix AHV, EVE-NG, Alma Linux, Debian 12, Windows Server 2022/2025, Windows 11

---

## Phase 1: Firewalls and DMZ segmentation

The company split its network so that a breach in one department cannot spread to the other.

| | Bank network | Finance network |
|---|---|---|
| Firewall | pfSense | VyOS |
| DMZ services | HTTP, FTP | HTTP, FTP, TFTP |
| Private segment | Windows Server 2025 DC | Windows Server 2022 DC |

- **pfSense:** WAN rules allow only the services the DMZ server needs (HTTP 80, FTP 21 plus a pinned passive range, TFTP data range, ICMP). The final rule is **block all, with logging**. The DMZ server is published with a **1:1 NAT**.
- **VyOS:** a **zone-based firewall** with three zones (PUBLIC, DMZ, PRIVATE). Each direction between zones is bound to its own rule set. See [`configs/vyos-zone-firewall.conf`](configs/vyos-zone-firewall.conf).
- **DMZ servers:** Alma Linux running Apache (`httpd`), `vsftpd`, and `tftp-server`. See [`configs/vsftpd.conf.excerpt`](configs/vsftpd.conf.excerpt).

## Phase 2: Seven VPNs

The company opened New York and Arizona offices and needed links to HQ that resist man-in-the-middle attacks.

| # | VPN | Type | Endpoints | Authentication |
|---|-----|------|-----------|----------------|
| 1 | IPsec IKEv2 | Site-to-site | pfSense ↔ pfSense2 (NY) | Mutual PSK, AES-256 / SHA-256 / DH14 |
| 2 | WireGuard | Site-to-site | VyOS ↔ VyOS2 (AZ) | Key pairs + preshared key |
| 3 | OpenVPN | Site-to-site | pfSense ↔ VyOS | Internal CA certificates + TLS auth key |
| 4 | IPsec IKEv2 | Client access | VyOS2 | Server certificate + **RADIUS** (EAP-MSCHAPv2 via Windows NPS) |
| 5 | L2TP/IPsec | Client access | VyOS | PSK + **RADIUS** (MS-CHAPv2) |
| 6 | OpenVPN | Client access | pfSense | Certificates + **LDAP** to Active Directory |
| 7 | WireGuard | Client access | pfSense2 | Client public key + preshared key |

Remote WireGuard users reach HQ through a second IPsec phase-2 entry on the NY↔HQ tunnel.

## Phase 3: Suricata as IDS and as IPS

VyOS has no built-in IDS, so the Finance side was rebuilt on pfSense for this phase. We chose **Suricata** for its pfSense integration, small footprint, and multithreaded engine, and installed it on Alma Linux (Security Onion was tried first but kept becoming unreachable after install).

A Kali Linux attacker ran a Metasploit exploit (`exploit/windows/http/manageengine_connectionid_write`) against a Metasploitable 3 decoy. We ran Suricata in both modes:

1. **IDS (out-of-band):** a pfSense bridge with a **span port** copied WAN traffic to a capture interface. Suricata analyzed the capture with `suricata -r` and logged the attack. It detects but does not block.
2. **IPS (inline):** the Suricata VM became the decoy's gateway. Forwarded traffic went through **NFQUEUE** (`iptables -A FORWARD -j NFQUEUE --queue-num 0`) and Suricata ran inline (`suricata -q 0`). **The same exploit failed**, and the drop was logged in `fast.log`. See [`configs/suricata-ips-setup.sh`](configs/suricata-ips-setup.sh).

**Final design:** IDS on the Bank network, where service availability matters most, and IPS protecting the Finance network.

## Phase 4: Network access control (802.1X)

Visitors were plugging into HQ wall jacks. Goal: only registered devices get on the business network.

- **pfSense captive portal**, backed by RADIUS on the domain controller.
- **PacketFence** (Debian 12) joined to Active Directory as the 802.1X / MAC-auth RADIUS server.
- A virtual **Aruba AOS-CX switch** in EVE-NG as the authenticator, with RADIUS Change-of-Authorization (CoA) configured and registration/isolation VLANs defined.
- Windows clients with 802.1X enabled.

**Honest result:** dynamic VLAN assignment **did not work** in the virtual environment. VLAN tags left EVE-NG but never reached PacketFence, and we had no access to the cluster's virtual switches to fix it. We fell back to a single VLAN, with access decisions enforced through PacketFence's roles and portal.

---

## Troubleshooting highlights

| Problem | Root cause | Fix |
|---|---|---|
| IPv4 clients couldn't FTP to the DMZ server, even with firewalls open | `vsftpd` was listening on **IPv6 only** | `listen=YES`, `listen_ipv6=NO` |
| TFTP connected on UDP 69 but transfers failed | TFTP moves data to **random ephemeral ports** | Pinned `--port-range 32000:33000` and opened that range on both firewalls |
| RADIUS rejected valid VPN users | NPS logs showed requests **falling through to a catch-all policy** that didn't allow EAP-MSCHAPv2 | Allowed EAP-MSCHAPv2 on the network policies |
| L2TP split-tunnel routes vanished after reboot | Routes weren't pushed to the client | PowerShell startup script to re-add routes |
| Whole lab network went down | Another team's **port-mirror loop** on the shared network | Ruled out our own IPs and routes, then resumed once the loop was removed |
| Suricata logs showed the wrong internal IPs | Hosts sat behind extra NAT | Re-addressed hosts so traffic passed through the sensor natively |
| PacketFence couldn't join AD (HTTP 422) | Missing client packages, not DNS | Installed `realmd`, `sssd`, `adcli`, `krb5-user` and rejoined |
| EVE-NG VM ran out of disk | Image storage | Grew the disk, then `pvresize`, `lvextend`, `resize2fs` |
| Metasploitable OVA wouldn't deploy | No permission on the cluster's image service | Deployed from a VM template instead |

## Lessons learned

- **Read the logs before changing rules.** The RADIUS problem was solved by reading the NPS logs, not by trying more permissive settings.
- **Check what the service is actually listening on before blaming the firewall.** We spent time opening firewall rules for FTP before finding it was bound to IPv6 only.
- **Use the firewall's own counters.** On VyOS, `run show firewall <name>` shows which rules packets are hitting, which quickly tells you whether the firewall is the problem.
- **Protocols with dynamic ports (FTP passive, TFTP) need pinned ranges** to work through strict firewalls.
- **IDS vs IPS is a business decision:** IDS can't break production traffic, while IPS can stop an attack but can also block legitimate users.
- **Virtualized labs have limits:** VLAN tagging across nested hypervisors can fail in ways you can't fix without access to the underlying platform.
- **Script repetitive setup.** Writing a script for client VPN configuration took longer up front but was much faster across seven VPNs.

## What I'd do differently

- **Stronger authentication on every remote-access VPN.** Some relied on pre-shared keys alone; certificate/TLS-based authentication with user credentials would be stronger.
- **IDS/IPS on every segment.** Only one segment and one host ended up protected by the inline IPS.
- **Restore strict firewall rules after troubleshooting.** Rules loosened to debug routing and NAT need to be put back.
- **For NAC in this environment:** run PacketFence inline rather than out-of-band (out-of-band couldn't talk to the virtual switch reliably), and prefer SNMP-based enforcement over RADIUS CoA, which didn't work with the switch here.

## Team

Built as a three-person team project.
