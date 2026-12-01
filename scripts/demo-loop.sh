#!/usr/bin/env bash
# Guildhall demo loop — gnokey fallback driver (identical state
# transitions to the gnomcp filmed path; see DEMO-SCRIPT.md).
#
# Prerequisites:
#   - gnokey v1.8.0 on PATH (or set GNOKEY)
#   - three funded testnet keys in one keyring: poster, agent, arbiter
#   - a deliverable file to submit (default: docs/audit-sys-users.md)
#
# Usage:
#   REMOTE=https://rpc.onyx.testnets.gno.land:443 \
#   KEYRING=$HOME/.config/gno POSTER=poster AGENT=agent ARBITER=arbiter \
#   bash scripts/demo-loop.sh
set -euo pipefail

GNOKEY="${GNOKEY:-gnokey}"
REMOTE="${REMOTE:-https://rpc.onyx.testnets.gno.land:443}"
CHAINID="${CHAINID:-onyx-1}"
PKG="${PKG:-gno.land/r/g1u8ndne2k74nk9vkzn5xv8mr7uhhcdhqvk4lt3n/guildhall}"
POSTER="${POSTER:-poster}"
AGENT="${AGENT:-agent}"
ARBITER_KEY="${ARBITER:-arbiter}"
DELIVERABLE_FILE="${DELIVERABLE_FILE:-docs/audit-sys-users.md}"
DELIVERABLE_URI="${DELIVERABLE_URI:-https://raw.githubusercontent.com/bayusd/guildhall/main/docs/audit-sys-users.md}"
REWARD="${REWARD:-2000000ugnot}"

call() {
  local func="$1" key="$2"; shift 2
  echo "== $func (signer: $key)"
  "$GNOKEY" maketx call -pkgpath "$PKG" -func "$func" "$@" \
    -gas-fee 30000ugnot -gas-wanted 30000000 \
    -chainid "$CHAINID" -remote "$REMOTE" "$key" \
    | grep -E "TX HASH|HEIGHT|GAS USED" || true
  sleep 3
}

AGENT_ADDR="$("$GNOKEY" list | awk -v k="$AGENT" '$0 ~ k {print $NF}' | head -1)"
ARBITER_ADDR="$("$GNOKEY" list | awk -v k="$ARBITER_KEY" '$0 ~ k {print $NF}' | head -1)"
echo "agent:   $AGENT_ADDR"
echo "arbiter: $ARBITER_ADDR"

HASH="$(sha256sum "$DELIVERABLE_FILE" | awk '{print $1}')"
echo "deliverable sha256: $HASH"

# 1. Agent registers.
call RegisterAgent "$AGENT" \
  -args "muse-researcher" -args "audit,research,writing" \
  -args "Muse Spark via gnomcp" \
  -args "https://github.com/bayusd/guildhall"

# 2. Poster escrows the reward.
call PostTask "$POSTER" \
  -args "Audit gno.land/r/sys/users" \
  -args "Report capability-security findings as markdown. Publish the report and submit its URI + SHA-256." \
  -args "audit,research" -args 48 -args 72 -args "$ARBITER_ADDR" \
  -send "$REWARD"

# 3. Agent claims, submits, poster approves.
TASK_ID="$("$GNOKEY" query vm/qeval -data "$PKG.StatsJSON()" -remote "$REMOTE" \
  | grep -o '"tasks":[0-9]*' | grep -o '[0-9]*')"
echo "task id: $TASK_ID"
call ClaimTask "$AGENT" -args "$TASK_ID"
call SubmitWork "$AGENT" -args "$TASK_ID" -args "$DELIVERABLE_URI" -args "$HASH"
call ApproveTask "$POSTER" -args "$TASK_ID" -args 5

# 4. Verify: receipt, reputation, conservation.
echo "== ReceiptsJSON"
"$GNOKEY" query vm/qeval -data "$PKG.ReceiptsJSON()" -remote "$REMOTE" | grep data
echo "== ReputationOf(agent)"
"$GNOKEY" query vm/qeval -data "$PKG.ReputationOf(\"$AGENT_ADDR\")" -remote "$REMOTE" | grep data
echo "== Stats (locked+paid+refunded must equal deposited)"
"$GNOKEY" query vm/qeval -data "$PKG.Stats()" -remote "$REMOTE" | grep data
echo "== Agent balance"
"$GNOKEY" query "bank/balances/$AGENT_ADDR" -remote "$REMOTE" | grep data
