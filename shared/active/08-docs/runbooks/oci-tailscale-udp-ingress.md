# Runbook: OCI VCN udp/41641 ingress for Tailscale direct connections

**Created**: 2026-12-14
**Scope**: `oci-cloud-server` / instance `instance-20260325-0039` in OCI region `phx` (`us-phoenix-1`)
**Verification tool**: `scripts/verify-oci-tailscale-udp-ingress.sh`

This runbook diagnoses and fixes the Oracle Cloud VCN ingress problem that
prevents reliable direct Tailscale connections to `oci-cloud-server`. It is
intentionally limited to read-only verification plus the manual OCI console or
OCI CLI network-security change. It does not change ssh, fwknop, Tailscale, or
host firewall configuration.

## Symptoms and captured evidence

Observed symptoms:

- Some LAN hosts eventually establish a direct Tailscale path to
  `oci.<tailnet>` at `161.153.91.163:41641`.
- `dtop202311` does not commit to a direct path and remains DERP-relayed.
- Windows↔OCI bulk transfer over the relay is effectively unusable
  (measured around 3 KB/s).

Packet-capture evidence:

- Fresh plaintext UDP probe datagrams sent from LAN hosts to
  `161.153.91.163:41641` did **not** arrive on the instance's primary
  interface `enp0s6`: zero matching probe packets in `tcpdump`.
- During the same kind of capture, established Tailscale/WireGuard flows on
  udp/41641 passed hundreds of packets bidirectionally. One unfiltered 8-second
  capture saw 1,410 udp/41641 packets while none of the marked fresh probes
  arrived.
- `tailscale ping` can nevertheless sometimes establish a direct path. That is
  consistent with stateful egress pinholes and NAT traversal racing; it does
  not prove that unsolicited inbound udp/41641 is allowed.

The probe datagrams are deliberately not valid WireGuard packets. They only
test network reachability up to the OCI interface. If they arrive, Tailscale
will drop them because WireGuard authenticates every packet.

## Mechanism

Tailscale direct connections use WireGuard, normally on udp/41641 for this
fleet. Oracle VCN security lists and network security groups (NSGs) are
stateful when the rule is not marked stateless: outbound traffic from the
instance can create a temporary return-traffic pinhole, while unrelated new
inbound traffic remains denied.

If udp/41641 ingress is absent or source-restricted in the security list or an
attached NSG, a direct path can still occasionally be established when OCI
happens to send outbound first or when NAT traversal otherwise aligns. That
produces the observed asymmetric, racy behavior: some peers sometimes become
direct, while peers that need to initiate toward OCI — notably Windows host
`dtop202311` — stay relayed.

The required network-security rule is:

| Field | Value |
|---|---|
| Direction | Ingress |
| Source type | CIDR |
| Source | `0.0.0.0/0` |
| IP protocol | UDP |
| Source port range | All |
| Destination port range | `41641` |
| Stateless | No / unchecked (stateful) |
| Description | `tailscale-wireguard-udp-41641` |

`0.0.0.0/0` is acceptable here because the listener is WireGuard: packets
without valid WireGuard authentication are dropped silently by design. This is
the standard Tailscale exposure model. Do **not** use this runbook to open
tcp/22. Public ssh is intentionally closed and protected by fwknop SPA; that is
unrelated to Tailscale udp/41641.

## Before-change verification

Run the verification script from the control machine on the LAN:

```bash
scripts/verify-oci-tailscale-udp-ingress.sh
```

Expected failing evidence before the VCN change:

- `FAIL: no marked UDP probe arrived at OCI`
- possibly `PASS` for the local Tailscale target peer if an outbound-punched
  direct path happens to exist; this does not contradict the UDP failure

To probe from another LAN macOS/Linux host instead of the control machine:

```bash
scripts/verify-oci-tailscale-udp-ingress.sh --probe-via lzkmbp2016
```

To inspect Tailscale path state from additional ssh-reachable macOS/Linux
hosts:

```bash
scripts/verify-oci-tailscale-udp-ingress.sh \
  --tailscale-only \
  --path-ssh lzkmbp2016 \
  --path-ssh kckinai
```

Notes:

- The script is read-only. It starts a time-bounded `tcpdump` over ssh and
  sends UDP datagrams; it does not modify any host or cloud resource.
- The UDP arrival check is the decisive before/after test. The Tailscale
  report is contextual because direct paths can be racily established through
  outbound stateful pinholes even while fresh inbound probes are blocked.
- Windows OpenSSH on `dtop202311` logs in as `ansible`, while the interactive
  Tailscale client state is owned by the desktop user. If `--path-ssh
  dtop202311` returns `401 Unauthorized: Tailscale already in use by ...`,
  check Tailscale interactively on that Windows host instead.

## Manual Oracle Console inspection

Perform these steps in the Oracle Cloud Console as an operator with network
administrator permission in the compartment containing the instance.

1. Sign in to the Oracle Cloud Console and select region **Phoenix**
   (`us-phoenix-1`, region key `phx`).
2. Open the navigation menu → **Compute** → **Instances**.
3. Select the correct compartment, then open instance
   **`instance-20260325-0039`**.
4. Under **Resources** → **Attached VNICs**, open the primary VNIC.
5. Record:
   - the **Subnet** used by the primary VNIC;
   - whether any **Network Security Groups** are attached to the VNIC.
6. Inspect the subnet's security lists:
   - open **Networking** → **Virtual cloud networks**;
   - open the VCN containing the subnet;
   - open **Subnets** → the subnet recorded above;
   - open each attached **Security List**;
   - inspect **Ingress Rules** for UDP destination port `41641` from
     `0.0.0.0/0`.
7. Inspect every attached NSG, if any:
   - from the VNIC details page, open each **Network Security Group**;
   - inspect its ingress rules for UDP destination port `41641` from
     `0.0.0.0/0`.
8. Treat a rule as insufficient if any of these are true:
   - no UDP/41641 ingress rule exists;
   - the source is a narrow CIDR rather than `0.0.0.0/0`;
   - the destination port range does not include exactly/cover port `41641`;
   - the rule is TCP rather than UDP.

Oracle evaluates the union of the security rules in the subnet's security
lists and in all NSGs attached to the VNIC: a packet is allowed when **any**
applicable security-list or NSG rule allows it. Therefore one correct rule in
one applicable layer is sufficient, but all layers must be inspected to find
whether the rule is missing entirely or present but too narrow.

## Manual Oracle Console fix

If the instance uses an NSG, prefer adding the rule there because NSG rule
addition is additive and does not require replacing an existing rule list.

### NSG path (preferred when an NSG is attached)

1. Console → **Networking** → **Virtual cloud networks** → select the VCN.
2. Under **Resources**, select **Network Security Groups**.
3. Open the NSG attached to the instance's primary VNIC.
4. Select **Add rules** / **Add ingress rule**.
5. Enter:
   - **Direction**: Ingress
   - **Source type**: CIDR
   - **Source CIDR**: `0.0.0.0/0`
   - **IP protocol**: UDP
   - **Source port range**: leave blank / All
   - **Destination port range**: `41641`
   - **Stateless**: unchecked
   - **Description**: `tailscale-wireguard-udp-41641`
6. Save the rule.

If multiple NSGs are attached, inspect them all. Add the rule to each NSG that
is intended to govern this instance's public ingress; do not duplicate it into
NSGs unrelated to this VNIC.

### Security-list path

1. Console → **Networking** → **Virtual cloud networks** → select the VCN.
2. Under **Resources**, select **Subnets**.
3. Open the subnet used by the primary VNIC.
4. Open the attached security list used for public ingress.
5. Select **Add ingress rules**.
6. Enter the same values as above:
   - **Source type**: CIDR
   - **Source CIDR**: `0.0.0.0/0`
   - **IP protocol**: UDP
   - **Source port range**: leave blank / All
   - **Destination port range**: `41641`
   - **Stateless**: unchecked
   - **Description**: `tailscale-wireguard-udp-41641`
7. Save the rule.

Do not remove or broaden any existing ssh/fwknop rules. In particular, do not
open public tcp/22 as part of this fix.

## OCI CLI inspection

No OCI CLI credentials are configured on the infrahub control machine. Run
these commands from a machine/session where the operator has configured OCI
CLI credentials, or adapt them for Cloud Shell. Set these variables first:

```bash
COMPARTMENT_OCID='ocid1.compartment.oc1..replace-me'
INSTANCE_NAME='instance-20260325-0039'
```

Discover the instance, VNIC, subnet, security lists, and NSGs:

```bash
INSTANCE_JSON=$(oci compute instance list \
  --compartment-id "$COMPARTMENT_OCID" \
  --display-name "$INSTANCE_NAME" \
  --all)
INSTANCE_OCID=$(printf '%s' "$INSTANCE_JSON" | jq -r '.data[0].id')

VNIC_ATTACHMENT_OCID=$(oci compute vnic-attachment list \
  --compartment-id "$COMPARTMENT_OCID" \
  --instance-id "$INSTANCE_OCID" \
  --all | jq -r '.data[0].id')

VNIC_OCID=$(oci compute vnic-attachment get \
  --vnic-attachment-id "$VNIC_ATTACHMENT_OCID" | jq -r '.data."vnic-id"')

oci network vnic get --vnic-id "$VNIC_OCID" \
  | jq '.data | {public_ip:."public-ip", private_ip:."private-ip", subnet_id:."subnet-id", nsg_ids:."nsg-ids"}'

SUBNET_OCID=$(oci network vnic get --vnic-id "$VNIC_OCID" | jq -r '.data."subnet-id"')
oci network subnet get --subnet-id "$SUBNET_OCID" \
  | jq '.data | {cidr:."cidr-block", vcn_id:."vcn-id", security_list_ids:."security-list-ids"}'
```

Inspect subnet security-list ingress rules:

```bash
for SECLIST_OCID in $(oci network subnet get --subnet-id "$SUBNET_OCID" \
  | jq -r '.data."security-list-ids"[]'); do
  echo "security-list $SECLIST_OCID"
  oci network security-list get --security-list-id "$SECLIST_OCID" \
    | jq '.data."ingress-security-rules"'
done
```

Inspect NSG rules for each NSG attached to the VNIC:

```bash
for NSG_OCID in $(oci network vnic get --vnic-id "$VNIC_OCID" \
  | jq -r '.data."nsg-ids"[]?'); do
  echo "nsg $NSG_OCID"
  oci network nsg rules list --nsg-id "$NSG_OCID" --all \
    | jq '.data[] | select(.direction=="INGRESS")'
done
```

A correct rule has protocol `17` (UDP), source `0.0.0.0/0`, and a UDP
destination port range whose minimum and maximum include `41641`.

## OCI CLI fix

### Additive NSG rule (preferred when applicable)

If the VNIC has an attached NSG that should govern this ingress, create this
file as `/tmp/tailscale-udp41641-nsg.json`:

```json
[
  {
    "description": "tailscale-wireguard-udp-41641",
    "direction": "INGRESS",
    "protocol": "17",
    "source": "0.0.0.0/0",
    "sourceType": "CIDR_BLOCK",
    "isStateless": false,
    "udpOptions": {
      "destinationPortRange": {
        "min": 41641,
        "max": 41641
      }
    }
  }
]
```

Then run:

```bash
oci network nsg rules add \
  --nsg-id "$NSG_OCID" \
  --security-rules file:///tmp/tailscale-udp41641-nsg.json
```

### Security-list update (replacement semantics — use care)

Security-list updates replace the entire ingress rule array. Do not run an
update containing only the Tailscale rule unless you intentionally want to
delete every other ingress rule.

Export the current rules and prepare a merged file:

```bash
oci network security-list get --security-list-id "$SECLIST_OCID" \
  | jq '.data."ingress-security-rules"' \
  > /tmp/current-ingress-rules.json
```

Edit `/tmp/current-ingress-rules.json` into
`/tmp/merged-ingress-rules.json`, preserving every existing rule and adding
this object:

```json
{
  "description": "tailscale-wireguard-udp-41641",
  "isStateless": false,
  "protocol": "17",
  "source": "0.0.0.0/0",
  "udpOptions": {
    "destinationPortRange": {
      "min": 41641,
      "max": 41641
    }
  }
}
```

If the exported existing rules use hyphenated keys, normalize them to the OCI
CLI input shape before updating; generate the expected shape with:

```bash
oci network security-list create \
  --generate-param-json-input ingress-security-rules
```

After reviewing the merged file, apply it:

```bash
oci network security-list update \
  --security-list-id "$SECLIST_OCID" \
  --ingress-security-rules file:///tmp/merged-ingress-rules.json \
  --force
```

Immediately re-run the inspection command and confirm that all pre-existing
ingress rules are still present in addition to the Tailscale rule.

## After-change verification

1. From the control machine, run:

   ```bash
   scripts/verify-oci-tailscale-udp-ingress.sh
   ```

   Required pass evidence:

   - `PASS: OCI observed ... marked UDP probe packet(s) on enp0s6`
   - `PASS: local Tailscale target peer has a direct path`
   - final `PASS: all enabled verification checks passed`

2. Check at least one additional LAN host where possible:

   ```bash
   scripts/verify-oci-tailscale-udp-ingress.sh \
     --probe-via lzkmbp2016 \
     --path-ssh lzkmbp2016
   ```

3. On `dtop202311`, check Tailscale interactively because the ssh service
   account cannot necessarily query the interactive user's Tailscale client:

   ```powershell
   tailscale ping oci
   tailscale status
   ```

   Desired evidence: the ping eventually reports
   `via 161.153.91.163:41641` instead of only `via DERP(...)`, and sustained
   Windows↔OCI traffic no longer collapses to the multi-KB/s DERP path.

4. If direct paths initially flap, wait one to two minutes and re-run the
   script. Tailscale may keep using an existing relayed path until the next
   path-selection round; the marked UDP arrival check should still pass
   immediately after the VCN rule is correct.

## Fallback operations while ingress is broken

The registry-normal workflow is documented in `AGENTS.md` invariant #2 and
implemented by `scripts/build-and-push-images.sh`: build on the control
machine, push to the local registry, and pull on the target. While OCI ingress
is broken, large Windows↔OCI pulls can be too slow because they traverse DERP.

The temporary operational fallback is the LAN-local registry / side-load path:
keep bulk image movement on the fast `192.168.12.x` LAN. In short, either pull
from a LAN registry mirror when the separate LAN image-distribution effort
provides one, or side-load a small number of images with `docker save -o`,
LAN transfer (`scp`, SMB, or another local file copy), and `docker load -i` on
the target Docker host. Do not route those bulk transfers through the OCI
registry merely because it is the normal path.

That fallback is only a workaround for bulk transfer pain and is intentionally
not specified in detail here; the detailed runbook belongs to the LAN
image-distribution effort. It does not replace this VCN fix, because DERP
relaying also affects normal Tailscale connectivity and operations unrelated
to image transfer.

## References

- Oracle security-rule model: <https://docs.oracle.com/en-us/iaas/Content/Network/Concepts/securityrules.htm>
- OCI CLI security-list update replacement semantics: <https://docs.oracle.com/en-us/iaas/tools/oci-cli/latest/oci_cli_docs/cmdref/network/security-list/update.html>
- OCI CLI NSG rule addition: <https://docs.oracle.com/en-us/iaas/tools/oci-cli/latest/oci_cli_docs/cmdref/network/nsg/rules/add.html>

## Rollback / safety notes

- Removing the udp/41641 ingress rule returns OCI to the broken/racy state;
  there is no separate rollback needed for the verification tooling because it
  changes nothing.
- If exposure concern arises, remember that WireGuard packets are authenticated
  cryptographically. An unauthenticated sender cannot establish a session or
  elicit application data merely because udp/41641 is reachable.
- Do not compensate by opening tcp/22 publicly. fwknop SPA is the intended ssh
  access control.
