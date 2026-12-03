#!/usr/bin/env bash
# Suricata inline IPS on Alma Linux, using NFQUEUE.
# The protected host (172.18.3.20) uses this VM (172.18.3.10) as its gateway,
# and pfSense has a static route to 172.18.3.20/32 via this VM.

# Install and update rules
sudo dnf install -y epel-release
sudo dnf install -y suricata
sudo suricata-update

# Route traffic through this box
sudo sysctl -w net.ipv4.ip_forward=1

# Send all forwarded packets to Suricata for an accept/drop verdict
sudo iptables -A FORWARD -j NFQUEUE --queue-num 0

# /etc/suricata/suricata.yaml:
#   HOME_NET: "[172.18.3.0/24]"
#   nfq: fail-open: yes   # traffic still flows if Suricata stops (availability over security)
sudo systemctl restart suricata

# Run inline on queue 0
sudo suricata -v -q 0

# Watch for alerts and drops
# tail -f /var/log/suricata/fast.log

# --- IDS mode, for comparison: offline analysis of a span-port capture ---
# sudo suricata -r capture.pcap
