# pia-port-forward — TLS SAN mismatch on the tunnel gateway's :19999 cert

**Open.** First observed ≥ 2026-12-17 (pre-dates the bare-metal cutover). Port
forwarding is the only unresolved failed unit on melon.

### Problem

`pia-port-forward.service` (in the pia namespace, timer every 15 min) calls PIA's
port-forward API at the tunnel gateway (`getSignature`/`bindPort`, port 19999)
using the credentials + CA extracted from the `.ovpn` in `secrets/pia-vpn.age`.
The gateway's certificate has **no SAN for `ca-montreal.privacy.network`**, so
curl fails with exit 60 (`unable to get local issuer certificate` / cert name
mismatch). Signature: 74 `curl: (60)` failures this boot; on the VM, 1067 starts
with 0 successes. This is *not* the 2026-11-22 issuer-class fix (that one added
the system CA bundle + the .ovpn CA to the trust file — the current failure is a
name/SAN mismatch on the peer cert, not an untrusted issuer).

Consequences while broken: no inbound peers on the forwarded port (port forwarding
is how transmission accepts inbound connections through PIA); the tunnel itself
stays up (`vpn-confinement-openvpn@pia` is active; `pia-port-forward-apply`
never gets a new port to push).

### Options (user decision)

1. **Rotate the region/server** — a fresh `.ovpn` for a different region whose
   gateway serves a properly-named cert (the issue-18 pattern; simplest and
   likely to just work — the SAN mismatch may be specific to the current
   gateway's cert).
2. **Diagnose first** — inspect the served cert from inside the namespace:
   `sudo ip netns exec pia openssl s_client -connect 10.14.128.1:19999
   -servername ca-montreal.privacy.network -showcerts </dev/null` and confirm
   which name it carries, then decide (upstream config vs our trust bundle).
3. **Accept and monitor** — file as known noise; transmission keeps working
   through DHT/PEX without inbound ports, at reduced peer reachability.

### References

- `docs/debug/transmission.md` (port-forward + PF log signatures)
- `docs/issues/18-pia-endpoint-rotation-tunnel-outage.md` (server-rotation class)
- `generic/server/arr.nix` + `modules/vpn-confinement/` (the PF script and
  trust-bundle concatenation)
