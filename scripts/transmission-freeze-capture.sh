#!/usr/bin/env bash
# Captures the discriminating evidence for a wedged transmission daemon
# (the single-thread freeze class, docs/debug/transmission.md): per-thread
# wchan + stack for transmission and openvpn, their socket tables, the host
# veth counters, and the tunnel status file — sampled repeatedly so a
# *crawling* (not deadlocked) daemon is caught mid-block.
#
# Run DURING a freeze, on melon (root needed for /proc/<pid>/task/*/stack):
#   sudo bash ~/repos/nixos/scripts/transmission-freeze-capture.sh
# Everything lands in /tmp/transmission-freeze-<timestamp>/ as plain text.
# Copy the directory off (or read it back over ssh) once it finishes —
# ~36 s of fast+slow sampling.
#
# Reading the output (2026-09-18/19 wedge forensics, docs/debug/transmission.md):
#   - wchan/stack module tags name the blocker directly: [zfs]/[ext4]/dm-*
#     = blocked on a block device; sk_wait_event/tun/network tags = blocked
#     on the tunnel data path; a main thread in futex_wait with a worker
#     thread blocked in I/O = session thread waiting on the disk worker.
#   - transmission.net: many SYN_SENT = peer connects not completing
#     (tunnel path trouble); the st column state counts per sample.
#   - host-net-dev: vh-* tx/rx (host side of the pia netns veth) collapsing
#     = no torrent traffic; eno1 = physical WAN.
#   - pia.status: mtime stalls (openvpn stops rewriting) = tunnel liveness
#     loss; TUN/TAP byte deltas between samples = data still flowing.
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "run with sudo: sudo bash $0" >&2
  exit 1
fi

OUT="/tmp/transmission-freeze-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"

transmission_pid=$(systemctl show transmission.service -p MainPID --value)
openvpn_pid=$(systemctl show 'vpn-confinement-openvpn@pia.service' -p MainPID --value)
echo "transmission PID: $transmission_pid" > "$OUT/pids.txt"
echo "openvpn PID: $openvpn_pid" >> "$OUT/pids.txt"

# --- one-shot context -------------------------------------------------------

{
  systemctl show transmission.service 'vpn-confinement-openvpn@pia.service' \
    'vpn-confinement-netns@pia.service' \
    -p Id,ActiveState,SubState,MainPID,ActiveEnterTimestamp,NRestarts,Result
  echo "--- failed units ---"
  systemctl list-units --state=failed --no-legend --plain
  echo "--- journal tail ---"
  journalctl -u transmission.service -u vpn-confinement-openvpn@pia.service \
    -u vpn-confinement-netns@pia.service -n 30 --no-pager
} > "$OUT/units.txt"

probe() { # <outfile> — 409 fast = answering; hang/refused = wedged/down
  local out=$1
  {
    echo "RPC probe $(date '+%F %T.%N %Z')"
    curl -sS -m 3 -o /dev/null \
      -w 'code=%{http_code} time_total=%{time_total}\n' \
      http://169.254.140.42:9091/transmission/rpc || echo "probe failed/hung"
  } > "$out"
}
probe "$OUT/rpc-probe-start.txt"

# --- per-sample helpers -----------------------------------------------------

dump_stacks() { # <pid> <outfile>
  local pid=$1 out=$2
  {
    echo "=== /proc/$pid/status ==="
    grep -E '^(State|Threads|voluntary_ctxt_switches|nonvoluntary_ctxt_switches)' \
      "/proc/$pid/status" 2>/dev/null || echo "no /proc/$pid/status"
    for t in /proc/"$pid"/task/*; do
      [[ -r "$t/comm" ]] || continue
      echo "--- tid $(basename "$t") comm $(cat "$t/comm") ---"
      echo "wchan: $(cat "$t/wchan" 2>/dev/null)"
      cat "$t/stack" 2>/dev/null || echo "(stack unreadable/empty)"
    done
  } > "$out"
}

dump_net() { # <pid> <outfile> — netns view of the process's sockets
  local pid=$1 out=$2 f
  {
    for f in tcp tcp6 udp udp6; do
      [[ -r "/proc/$pid/net/$f" ]] || { echo "no /proc/$pid/net/$f"; continue; }
      echo "=== $f ==="
      cat "/proc/$pid/net/$f"
      if [[ $f == tcp* ]]; then
        echo "--- state counts ---"
        awk 'NR>1 {print $4}' "/proc/$pid/net/$f" | sort | uniq -c | sort -rn
      fi
    done
  } > "$out"
}

sample() { # <dir>
  local dir=$1
  mkdir -p "$dir"
  if (( transmission_pid > 1 )); then
    dump_stacks "$transmission_pid" "$dir/transmission.stacks"
    dump_net "$transmission_pid" "$dir/transmission.net"
  else
    echo "transmission.service has no MainPID (unit down?)" > "$dir/transmission.stacks"
  fi
  if (( openvpn_pid > 1 )); then
    dump_stacks "$openvpn_pid" "$dir/openvpn.stacks"
  else
    echo "openvpn has no MainPID" > "$dir/openvpn.stacks"
  fi
  cat /proc/net/dev > "$dir/host-net-dev"
  cat /run/openvpn/pia.status > "$dir/pia.status" 2>/dev/null \
    || echo "(no status file)" > "$dir/pia.status"
  date '+%s.%N' > "$dir/sample-ts"
}

# --- samples: 6 fast (1s) then 6 slow (5s) ----------------------------------
# The fast phase catches a deadlocked thread; the slow phase catches a
# daemon that is *crawling* on repeated slow ops (the 2026-09-18 CIFS class).

for i in $(seq -w 1 6); do
  sample "$OUT/fast-$i"
  sleep 1
done
for i in $(seq -w 1 6); do
  sample "$OUT/slow-$i"
  sleep 5
done

probe "$OUT/rpc-probe-end.txt"

echo "capture complete: $OUT"
echo "copy it off for analysis, e.g.: scp -r melon:$OUT ."
