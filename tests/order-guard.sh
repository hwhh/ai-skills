#!/usr/bin/env bash
# hooks/order-guard: MCP tools whose name has an order, trade or money-movement word are blocked
# unless the first word is read-only; everything else passes, and unreadable input fails closed.
# The hook config must send every MCP call to the guard.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$ROOT/hooks/order-guard"
CASES=0

fail() { echo "FAIL: $*" >&2; exit 1; }

run() { # run INPUT -> sets code
  code=0
  printf '%s' "$1" | "$HOOK" >/dev/null 2>&1 || code=$?
}

expect() { # expect CODE NAME [RAW-INPUT]: NAME is a tool name unless RAW-INPUT is given
  local want="$1" name="$2" input
  input="${3-$(jq -nc --arg n "$name" '{tool_name: $n, tool_input: {}}')}"
  run "$input"
  [ "$code" = "$want" ] || fail "$name: exit $code, want $want"
  CASES=$((CASES + 1))
}

expect 2 mcp__my-broker-srv__place_equity_order
expect 2 mcp__my-broker-srv__exercise_option
expect 2 mcp__my-broker-srv__cancel_equity_order
expect 0 mcp__srv__get_equity_quotes
expect 0 Bash
expect 2 mcp__srv__replace_equity_order
expect 2 mcp__srv__modify_order
expect 2 mcp__srv__update_option_order
expect 2 mcp__srv__submit_order
expect 0 mcp__srv__replace_x
expect 0 mcp__srv__update_watchlist
expect 0 mcp__srv__update_alert
expect 0 mcp__srv__get_equity_orders
expect 2 mcp__broker__placeOrder
expect 2 mcp__broker__PlaceOrder
expect 2 mcp__broker__cancelOrder
expect 2 mcp__broker__cancel_all
expect 2 mcp__broker__create_order
expect 2 mcp__broker__new_order
expect 2 mcp__broker__sell_stock
expect 2 mcp__broker__buy_crypto
expect 2 mcp__broker__close_position
expect 2 mcp__broker__close_all_positions
expect 2 mcp__broker__liquidate_all
expect 2 mcp__broker__transfer_funds
expect 2 mcp__broker__withdraw_cash
expect 2 mcp__broker__deposit_funds
expect 2 mcp__broker__exercise_option
expect 2 mcp__broker__cancel_option_exercise
expect 2 mcp__broker__decline_trade_approval
expect 2 mcp__broker__review_equity_order
expect 0 mcp__broker__get_equity_orders
expect 0 mcp__broker__list_positions
expect 0 mcp__broker__preview_crypto_order
expect 0 mcp__broker__get_trade_approvals
expect 0 mcp__broker__search
expect 0 mcp__broker__create_alert
expect 0 mcp__broker__add_to_watchlist
expect 0 mcp__broker__update_watchlist
expect 0 mcp__tracker__save_issue
expect 0 broker__place_order
expect 2 mcp__broker__
expect 2 mcp__broker__-_
expect 2 "malformed JSON" '{not json'
expect 2 "empty stdin" ''

err="$(printf '%s' '{"tool_name":"mcp__s__place_x"}' | "$HOOK" 2>&1 >/dev/null || true)"
[ "$err" = "order-guard: blocked: brokerage order, trade and money-movement tools are owner-only" ] || fail "block reason: $err"

# A failing normaliser must block, not leave the name with no words.
fake="$(mktemp -d)"
trap 'rm -rf "$fake"' EXIT
printf '#!/bin/sh\nexit 1\n' >"$fake/sed"
chmod +x "$fake/sed"
code=0
printf '%s' '{"tool_name":"mcp__broker__place_equity_order"}' | PATH="$fake:$PATH" "$HOOK" >/dev/null 2>&1 || code=$?
[ "$code" = 2 ] || fail "failing sed: exit $code, want 2"
CASES=$((CASES + 1))

# Both manifests must send MCP calls to the same guard.
for app in claude codex; do
  matcher="$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | endswith("/order-guard"))) | .matcher' "$ROOT/hooks/$app-hooks.json")"
  [[ "mcp__x__placeOrder" =~ $matcher ]] || fail "$app matcher '$matcher' does not select mcp__x__placeOrder"
  CASES=$((CASES + 1))
done
# Existing Codex definitions stay at their original indices: trust keys include these indices.
jq -e '
  .hooks.UserPromptSubmit == [{hooks:[{type:"command",command:"$HOME/.local/bin/agent-awake"}]}]
  and .hooks.PreToolUse[0:2] == [
    {hooks:[{type:"command",command:"$HOME/.local/bin/agent-awake"}]},
    {matcher:"Bash",hooks:[{type:"command",command:"$HOME/.local/bin/agent-guard",timeout:10}]}]
  and .hooks.Stop == [{hooks:[{type:"command",command:"$HOME/.local/bin/agent-awake"}]}]
  and .hooks.PreToolUse[2].matcher == "mcp__.*"
  and .hooks.PreToolUse[2].hooks[0].command == "$HOME/.local/bin/order-guard"
' "$ROOT/hooks/codex-hooks.json" >/dev/null || fail "Codex hook indices/definitions changed"
CASES=$((CASES + 1))

echo "PASS: order-guard ($CASES cases)"
