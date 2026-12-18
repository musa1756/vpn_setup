#!/usr/bin/env bash
set -euo pipefail

# Read-only health & security check for both VPN nodes (MSK Bridge + AMS3 Exit).
# Relies on SSH aliases vpn-msk and vpn-ams3 in ~/.ssh/config (see docs/OPERATIONS.md).

check_node() {
  local label="$1"
  local alias="$2"

  echo "============================================================"
  echo "  ${label} (${alias})"
  echo "============================================================"

  ssh -o BatchMode=yes -o ConnectTimeout=8 "${alias}" '
    set -euo pipefail
    printf "Hostname:   %s\n" "$(hostname)"
    printf "Uptime:     %s\n" "$(uptime -p)"
    printf "Load:       %s\n" "$(cut -d" " -f1-3 /proc/loadavg)"
    printf "Memory:     %s\n" "$(free -h | awk "/^Mem:/ {print \$3 \" / \" \$2 \" (avail: \" \$7 \")\"}")"
    printf "Swap:       %s\n" "$(free -h | awk "/^Swap:/ {print \$3 \" / \" \$2}")"
    printf "Disk (/):   %s\n" "$(df -h / | awk "NR==2 {print \$3 \" / \" \$2 \" (\" \$5 \")\"}")"
    echo ""
    echo "Services:"
    for svc in vpn-guard xray hysteria-server ufw certbot.timer unattended-upgrades; do
      state=$(systemctl is-active "$svc" 2>/dev/null || true)
      printf "  %-22s %s\n" "$svc" "${state:-unknown}"
    done
    echo ""
    echo "Memory limits (systemd drop-in):"
    printf "  xray:     %s\n" "$(systemctl show xray --property=MemoryMax --value)"
    printf "  hysteria: %s\n" "$(systemctl show hysteria-server --property=MemoryMax --value)"
    echo ""
    echo "Security checks:"
    pw_auth=$(sshd -T 2>/dev/null | awk "/^passwordauthentication / {print \$2}")
    auth_m=$(sshd -T 2>/dev/null | awk "/^authenticationmethods / {print \$2}")
    tcp_fwd=$(sshd -T 2>/dev/null | awk "/^allowtcpforwarding / {print \$2}")
    printf "  sshd:     password=%s methods=%s tcpfwd=%s\n" "$pw_auth" "$auth_m" "$tcp_fwd"
    hy2_auth=$(awk "/^auth:/{f=1;next} f && /type:/{print \$2; exit}" /etc/hysteria/config.yaml)
    printf "  hy2 auth: %s\n" "$hy2_auth"
    if ufw status | grep -qE " (80/tcp|443/udp) "; then
      echo "  ufw:      WARN — 80/tcp or 443/udp is open!"
    else
      echo "  ufw:      OK (80/tcp & 443/udp closed)"
    fi
    if nft list table inet vpn_guard >/dev/null 2>&1; then
      drops=$(nft list table inet vpn_guard | awk "/counter packets [0-9]+/ {for(i=1;i<=NF;i++) if(\$i==\"packets\") s+=\$(i+1)} END{print s+0}")
      echo "  nftables: ACTIVE (total dropped packets: ${drops})"
    else
      echo "  nftables: MISSING!"
    fi
    echo ""
    echo "Listening VPN ports:"
    ss -tulpn | awk "NR==1 || /:443 |:2053 |:8443 |:25443 |:10808 /" | sed "s/^/  /"
    echo ""
    echo "TLS Certificates:"
    certbot certificates 2>/dev/null | grep -E "Certificate Name|Expiry Date" | sed "s/^/  /" || echo "  (certbot not found)"
  '
  echo ""
}

check_node "RU Bridge" "vpn-msk"
check_node "EU Exit" "vpn-ams3"
