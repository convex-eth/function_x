#!/usr/bin/env python3
"""Rehearse the FX handoff at the RPC head and export only the tested Safe calls. Never broadcasts."""

import json
import os
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SAFE = "0xa3C5A1e09150B75ff251c1a7815A07182c3de2FB"
# Keccak of the six reviewed MultiSend records, not a Safe transaction hash or file checksum.
EXPECTED = "0x7bae2208feb1e662547e2cfc0f45fc25143d735fc4827b7ced9adb24d18a9201"


def keccak(text):
    return subprocess.check_output(["cast", "keccak", text], text=True).strip()


def serialize(obj):
    """Transaction Builder's checksum encoding (safe-react-apps/apps/tx-builder/src/lib/checksum.ts)."""
    if isinstance(obj, dict):
        keys = sorted(obj)
        return "{" + serialize(keys) + "".join(serialize(obj[k]) + "," for k in keys) + "}"
    if isinstance(obj, list):
        return "[" + ",".join(map(serialize, obj)) + "]"
    return json.dumps(obj, separators=(",", ":"), ensure_ascii=False)


def build(report):
    suite = report["test/GovernanceWiring.t.sol:GovernanceWiringTest"]["test_results"]
    happy = "testGovernanceWiringAndNewPool()"
    required = {happy, "testLastCallFailureRollsBackHandoff()", "testSecondBoosterHandoffWithFundedVault()"}
    if not required.issubset(suite) or any(test["status"] != "Success" for test in suite.values()):
        raise ValueError("Missing, skipped or failed rehearsal")
    fork, *rows = map(json.loads, suite[happy]["decoded_logs"])
    if any(type(fork[k]) is not int or fork[k] <= 0 for k in ("block", "createdAt", "chainId")):
        raise ValueError("Invalid fork metadata")
    if fork["chainId"] != 1 or fork["safe"] != SAFE or len(rows) != 6:
        raise ValueError("Wrong chain, Safe or call count")

    packed = bytearray()
    for row in rows:
        if (
            set(row) != {"to", "value", "data"}
            or row["value"] != "0"
            or not re.fullmatch(r"0x[0-9a-fA-F]{40}", row["to"])
            or not re.fullmatch(r"0x(?:[0-9a-fA-F]{2})+", row["data"])
        ):
            raise ValueError("Unexpected transaction format")
        data = bytes.fromhex(row["data"][2:])
        packed += b"\x00" + bytes.fromhex(row["to"][2:]) + bytes(32) + len(data).to_bytes(32, "big") + data
    if keccak("0x" + packed.hex()) != EXPECTED:
        raise ValueError("Transactions differ from reviewed FX handoff")

    batch = {
        "version": "1.0",
        "chainId": "1",
        "createdAt": fork["createdAt"],
        "meta": {
            "name": None,  # Safe normalizes the name to null for checksumming.
            "description": f"FX Booster handoff, six ordered calls. Fork block {fork['block']}.",
            "createdFromSafeAddress": SAFE,
        },
        "transactions": rows,
    }
    batch["meta"]["checksum"] = keccak(serialize(batch))
    batch["meta"]["name"] = "Convex FX Booster handoff"
    return fork["block"], batch


def main():
    if not os.environ.get("MAINNET_RPC_URL"):
        raise SystemExit("Set MAINNET_RPC_URL to an Ethereum mainnet RPC")
    run = subprocess.run(
        ["forge", "test", "--match-path", "test/GovernanceWiring.t.sol", "--json", "-vv"],
        cwd=ROOT,
        env=dict(os.environ, FX_WIRING_LIVE="true"),
        capture_output=True,
        text=True,
    )
    if run.returncode:
        raise SystemExit(
            "Rehearsal failed; inspect FX_WIRING_LIVE=true forge test --match-contract GovernanceWiringTest -vv"
        )
    block, batch = build(json.loads(run.stdout))
    path = ROOT / "deployments" / f"fx-governance-{block}.safe.json"
    path.parent.mkdir(exist_ok=True)
    path.write_text(json.dumps(batch, indent=2) + "\n", encoding="utf-8")
    print(f"Rehearsed block {block}; six calls, zero ETH. Review before signing: {path}")


if __name__ == "__main__":
    main()
