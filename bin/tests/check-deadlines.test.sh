#!/usr/bin/env bash
# Fixture tests for bin/check-deadlines, offline. gh is a shim that logs its arguments and serves
# GraphQL pages from fixtures/<prefix><cursor>.json (page 1 without a cursor); curl is a shim that
# logs its arguments and -K config, keeps the posted body, and answers with $SLACK_REPLY and
# $SLACK_CODE.
#
# Needs jq on PATH: run under `mise exec --`.
#
#   bin/tests/check-deadlines.test.sh   # exit 0 = all pass
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../check-deadlines"
command -v jq >/dev/null || { echo "these tests need jq on PATH — run: mise exec -- bash $0" >&2; exit 2; }
TMP="$(mktemp -d "${SCRATCH_DIR:-/tmp}/check-deadlines-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0
ok()  { echo "ok   - $1"; pass=$((pass + 1)); }
bad() { echo "FAIL - $1"; fail=$((fail + 1)); }

# ── shims ──────────────────────────────────────────────────────────────────────
BIN="$TMP/bin"
mkdir -p "$BIN"
cat >"$BIN/gh" <<'FAKE'
#!/usr/bin/env bash
args="$*"
echo "gh token=${GH_TOKEN:-} ${args//$'\n'/ }" >>"$LOG"
[ -z "${GH_FAIL:-}" ] || { echo "HTTP 401: Bad credentials" >&2; exit 1; }
page=1
for a in "$@"; do
  case "$a" in cursor=*) page="${a#cursor=}" ;; esac
done
cat "$GH_PAGES$page.json"
FAKE
cat >"$BIN/curl" <<'FAKE'
#!/usr/bin/env bash
all="$*"
echo "args ${all//$'\n'/ }" >>"$LOG"
[ -z "${CURL_FAIL:-}" ] || { echo "curl: (28) Operation timed out after 30000 milliseconds" >&2; exit 28; }
args=("$@")
for i in "${!args[@]}"; do
  case "${args[$i]}" in
    -K) echo "config $(cat "${args[$((i + 1))]}")" >>"$LOG" ;;
    --data-binary) [ "${args[$((i + 1))]}" = @- ] && cat >"$BODY" ;;
  esac
done
echo "url ${*: -1}" >>"$LOG"
printf '%s\n%s' "$SLACK_REPLY" "${SLACK_CODE:-200}"
FAKE
chmod +x "$BIN"/*

TOKEN=xoxb-test-token-never-printed
URL=https://github.com/example-org/my-app/issues
USERS="ALICE=U0000000001
  bob=U0000000002"
export LOG="$TMP/log" BODY="$TMP/body"
PAGES="$HERE/fixtures/deadlines-"
SLACK_REPLY='{"ok":true}' SLACK_CODE=200
EXTRA=()
# run ARGS… — environment from $PAGES, $SLACK_REPLY, $SLACK_CODE and $EXTRA
run() {
  : >"$LOG"; rm -f "$BODY"
  OUT="$(env -i PATH="$BIN:$PATH" HOME="$HOME" LOG="$LOG" BODY="$BODY" GH_PAGES="$PAGES" GH_TOKEN=gh-test \
    SLACK_REPLY="$SLACK_REPLY" SLACK_CODE="$SLACK_CODE" GITHUB_REPOSITORY=example-org/my-app \
    ${EXTRA[@]+"${EXTRA[@]}"} python3 "$SCRIPT" "$@" 2>&1)"
}
text() { jq -r .text "$BODY"; }
posted() { [ -s "$BODY" ] || grep -q '^args ' "$LOG"; }

# 1) the full report: selection, order, days left, mentions, escaping, Priority
SUMMARY="$TMP/summary.md" OUTPUT="$TMP/output"
EXTRA=(SLACK_BOT_TOKEN="$TOKEN" GITHUB_STEP_SUMMARY="$SUMMARY" GITHUB_OUTPUT="$OUTPUT")
run --today 2027-03-10 --slack-channel '#team-alerts' --slack-users "$USERS" --slack-fallback 'alice, dave'
rc=$?
[ $rc -eq 0 ] && ok "a full run exits 0" || bad "expected exit 0, got $rc: $OUT"
want="*Deadlines — example-org/my-app*: 6 due within 14 days, 1 overdue (10 open issues, 9 dated)
• *2027-03-05* · since 5 d · Start, unassigned · *2027-03-20* · in 10 d · Target · <$URL/8|my-app#8 Both dates> · Low · <@U0000000001> dave
• *2027-03-08* · overdue 2 d · Target · <$URL/1|my-app#1 Renew the signing certificate> · High · <@U0000000001>
• *2027-03-10* · today · Start, unassigned · <$URL/5|my-app#5 Start the migration> · <@U0000000001> dave
• *2027-03-12* · in 2 d · Target · <$URL/9|my-app#9 Unmapped | assignee> · Medium · carol
• *2027-03-15* · in 5 d · Target · <$URL/2|my-app#2 Rotate &lt;tokens&gt; &amp; keys> · <@U0000000001> dave
• *2027-03-24* · in 14 d · Target · <$URL/3|my-app#3 Move the backups> · Medium · <@U0000000002>"
[ "$(text)" = "$want" ] \
  && ok "message: counts in the header, a Start date since N d, a pipe in a title left alone, overdue first, both dates on one row, window's last day in, outside/assigned-start/future-start out" \
  || bad "wrong message:
$(text)"
jq -e '.channel == "#team-alerts" and .unfurl_links == false and (keys | sort) == ["channel", "text", "unfurl_links"]' \
  "$BODY" >/dev/null && ok "body is {channel, text, unfurl_links: false}" || bad "wrong body: $(cat "$BODY")"
[ "$(grep -c '^gh ' "$LOG")" -eq 2 ] && grep -q '^gh token=gh-test api graphql -f query=.* -f owner=example-org -f name=my-app$' "$LOG" \
  && grep -q '^gh .* -f name=my-app -f cursor=2$' "$LOG" && ok "two pages read, the second after the first's cursor, GH_TOKEN passed through" \
  || bad "gh calls: $(grep '^gh ' "$LOG")"
grep -q '^url https://slack.com/api/chat.postMessage$' "$LOG" && [ "$(grep -c '^args ' "$LOG")" -eq 1 ] \
  && grep -q '^args .*--max-time 30 ' "$LOG" && ok "one chat.postMessage, with a 30 s limit" || bad "curl calls: $(grep -v '^config' "$LOG")"
grep -qFx "config header = \"Authorization: Bearer $TOKEN\"" "$LOG" && grep -q '^args .*-K /dev/fd/' "$LOG" \
  && ok "the token reaches curl through -K" || bad "no token config: $(grep '^config' "$LOG")"
! grep '^args ' "$LOG" | grep -qF "$TOKEN" && ok "the token is not on curl's argv" || bad "token on argv: $(grep '^args' "$LOG")"
! grep -qF "$TOKEN" <<<"$OUT" && ok "the token is not printed" || bad "token printed: $OUT"
table="$(grep '^|' <<<"$OUT")"
[ "$(sed -n 3p <<<"$table")" = "| 2027-03-05, 2027-03-20 | -5, 10 | Start, Target | [my-app#8]($URL/8) | Both dates | Low |  |" ] \
  && [ "$(sed -n 4p <<<"$table")" = "| 2027-03-08 | -2 | Target | [my-app#1]($URL/1) | Renew the signing certificate | High | alice |" ] \
  && [ "$(sed -n 6p <<<"$table")" = "| 2027-03-12 | 2 | Target | [my-app#9]($URL/9) | Unmapped \\| assignee | Medium | carol |" ] \
  && [ "$(sed -n 7p <<<"$table")" = "| 2027-03-15 | 5 | Target | [my-app#2]($URL/2) | Rotate &lt;tokens&gt; & keys |  |  |" ] \
  && [ "$(sed -n 8p <<<"$table")" = "| 2027-03-24 | 14 | Target | [my-app#3]($URL/3) | Move the backups | Medium | Bob |" ] \
  && [ "$(wc -l <<<"$table")" -eq 8 ] && ok "Markdown table: one row per issue, days left negative when overdue, title tags and pipes escaped" \
  || bad "wrong table:
$OUT"
grep -qFx "10 open issues read, 9 with a date." <<<"$OUT" && [ "$(sed -n 3p <<<"$OUT")" = "10 open issues read, 9 with a date." ] \
  && ok "the report states what was read, under the heading" || bad "no read counts: $OUT"
[ "$(cat "$SUMMARY")" = "$(sed '$d' <<<"$OUT")" ] && ok "the report is appended to \$GITHUB_STEP_SUMMARY" \
  || bad "summary: $(cat "$SUMMARY")"
[ "$(cat "$OUTPUT")" = "due=6
overdue=1
issues=10
dated=9" ] && ok "\$GITHUB_OUTPUT gets due, overdue, issues and dated" || bad "outputs: $(cat "$OUTPUT")"

# 2) nothing due posts the one-line message
EXTRA=(SLACK_BOT_TOKEN="$TOKEN")
run --today 2026-01-01 --days 7 --slack-channel '#team-alerts'
rc=$?
[ $rc -eq 0 ] && [ "$(text)" = "*Deadlines — example-org/my-app*: nothing due in the next 7 days (10 open issues, 9 dated)." ] \
  && grep -qFx "Nothing due in the next 7 days." <<<"$OUT" && grep -qFx "10 open issues read, 9 with a date." <<<"$OUT" && ok "nothing due posts the one-line message" \
  || bad "nothing due: rc=$rc $OUT $(cat "$BODY" 2>/dev/null)"

# 3) --dry-run and an empty channel post nothing; posting without SLACK_BOT_TOKEN exits 2
run --today 2027-03-10 --slack-channel '#team-alerts' --dry-run
[ $? -eq 0 ] && ! posted && grep -q '^| 2027-03-05' <<<"$OUT" && ok "--dry-run reports and posts nothing" \
  || bad "dry-run: $OUT $(cat "$LOG")"
run --today 2027-03-10
[ $? -eq 0 ] && ! posted && ok "an empty channel posts nothing" || bad "empty channel: $OUT"
EXTRA=()
run --today 2027-03-10 --slack-channel '#team-alerts'
[ $? -eq 2 ] && ! posted && ! grep -q '^gh ' "$LOG" && grep -qF 'SLACK_BOT_TOKEN is not set' <<<"$OUT" \
  && ok "a channel without SLACK_BOT_TOKEN exits 2 before any request" || bad "no token: $OUT"

# 4) Slack failures exit 1 with Slack's error
EXTRA=(SLACK_BOT_TOKEN="$TOKEN")
SLACK_REPLY='{"ok":false,"error":"channel_not_found"}'
run --today 2027-03-10 --slack-channel '#team-alerts'
[ $? -eq 1 ] && grep -qF 'channel_not_found' <<<"$OUT" && ! grep -qF "$TOKEN" <<<"$OUT" \
  && ok "Slack ok: false exits 1 with the error" || bad "ok false: $OUT"
SLACK_REPLY='{"ok":true}' SLACK_CODE=500
run --today 2027-03-10 --slack-channel '#team-alerts'
[ $? -eq 1 ] && grep -qF 'HTTP 500' <<<"$OUT" && ok "a non-200 status exits 1" || bad "HTTP 500: $OUT"
SLACK_CODE=200
EXTRA=(SLACK_BOT_TOKEN="$TOKEN" CURL_FAIL=1)
run --today 2027-03-10 --slack-channel '#team-alerts'
[ $? -eq 1 ] && grep -qF 'curl exited 28' <<<"$OUT" && grep -qF 'Operation timed out' <<<"$OUT" && ! grep -qF "$TOKEN" <<<"$OUT" \
  && ok "a curl failure exits 1 with its error, the token not printed" || bad "curl failure: $OUT"

# 5) GitHub failures exit 1, never an empty list
EXTRA=(SLACK_BOT_TOKEN="$TOKEN" GH_FAIL=1)
run --today 2027-03-10 --slack-channel '#team-alerts'
[ $? -eq 1 ] && grep -qF 'Bad credentials' <<<"$OUT" && ! posted && ! grep -q '^| \|Nothing due' <<<"$OUT" \
  && ok "a gh failure exits 1 without a report or a post" || bad "gh failure: $OUT"
EXTRA=(SLACK_BOT_TOKEN="$TOKEN")
PAGES="$HERE/fixtures/deadlines-errors-"
run --today 2027-03-10 --slack-channel '#team-alerts'
[ $? -eq 1 ] && grep -qF 'Resource not accessible by integration' <<<"$OUT" && ! posted \
  && ok "a GraphQL errors response exits 1" || bad "GraphQL errors: $OUT"
PAGES="$HERE/fixtures/deadlines-"

# 6) custom field names and window
run --today 2027-03-10 --days 3 --target-field 'Start date' --start-field 'Nope' --priority-field 'Size' --dry-run
[ $? -eq 0 ] && [ "$(grep '^|' <<<"$OUT" | sed -n '3,$p' | cut -d'|' -f2,5 | tr -d ' ')" = "2027-03-01|[my-app#6]($URL/6)
2027-03-05|[my-app#8]($URL/8)
2027-03-10|[my-app#5]($URL/5)
2027-03-11|[my-app#7]($URL/7)" ] && ok "--target-field, --start-field and --days select by the named fields" \
  || bad "custom fields: $OUT"
grep -qFx "10 open issues read, 4 with a date." <<<"$OUT" && ok "dated counts the named fields" || bad "dated with custom fields: $OUT"
EXTRA=(GITHUB_OUTPUT="$OUTPUT")
: >"$OUTPUT"
run --today 2027-03-10 --target-field 'Done by' --start-field 'Not before'
[ $? -eq 0 ] && grep -qFx "10 open issues read, 0 with a date." <<<"$OUT" && grep -qFx "dated=0" "$OUTPUT" \
  && grep -qFx "issues=10" "$OUTPUT" && ok "fields no issue has: dated is 0, issues still counted" || bad "absent fields: $OUT $(cat "$OUTPUT")"

# 7) usage errors exit 2 before any request
for a in "--days x" "--days -1" "--today 2027-13-01" "--repo nope" "--slack-users alice" "--bogus"; do
  read -ra argv <<<"$a"
  run "${argv[@]}"
  [ $? -eq 2 ] && ! grep -q '^gh ' "$LOG" && ok "usage error exits 2: $a" || bad "usage '$a': $OUT"
done
EXTRA=(GITHUB_REPOSITORY=)
run --today 2027-03-10
[ $? -eq 2 ] && ok "no --repo and no GITHUB_REPOSITORY exits 2" || bad "no repo: $OUT"
EXTRA=()
run --repo example-org/other --today 2027-03-10
[ $? -eq 0 ] && grep -q '^gh .* -f owner=example-org -f name=other$' "$LOG" && ok "--repo overrides GITHUB_REPOSITORY" \
  || bad "--repo: $(cat "$LOG")"

echo "---"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
