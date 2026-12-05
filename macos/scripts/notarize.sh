#!/usr/bin/env bash
# Submit a file to Apple's notary service and poll until it finishes.
#
# Usage: notarize.sh <file> <label>
# Env:   ASC_KEY_PATH, KEY_ID, ISSUER_ID
#        NOTARY_POLL_SECONDS (default 30), NOTARY_MAX_MINUTES (default 150)
#
# Unlike `notarytool submit --wait`, this prints the submission ID right away
# and logs progress, so a slow first-time notarization stays visible and can be
# looked up later with `xcrun notarytool info <id>`.
set -euo pipefail

FILE="$1"
LABEL="$2"
POLL="${NOTARY_POLL_SECONDS:-30}"
MAX_MINUTES="${NOTARY_MAX_MINUTES:-150}"
AUTH=(--key "$ASC_KEY_PATH" --key-id "$KEY_ID" --issuer "$ISSUER_ID")
OUT_DIR="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
JSON="$OUT_DIR/notary-$LABEL.json"

json_field() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$1" "$2"
}

xcrun notarytool submit "$FILE" "${AUTH[@]}" --output-format json > "$JSON"
cat "$JSON"
SUBMISSION_ID=$(json_field "$JSON" id)
if [ -z "$SUBMISSION_ID" ]; then
  echo "notarytool did not return a submission ID for $LABEL" >&2
  exit 1
fi
echo "::notice title=Notary submission ($LABEL)::$SUBMISSION_ID"

DEADLINE=$(( $(date +%s) + MAX_MINUTES * 60 ))
STATUS=""
while :; do
  if xcrun notarytool info "$SUBMISSION_ID" "${AUTH[@]}" --output-format json > "$JSON" 2>/dev/null; then
    STATUS=$(json_field "$JSON" status)
  else
    STATUS="(info request failed, retrying)"
  fi
  echo "$(date -u +%H:%M:%S) $LABEL notarization: $STATUS"
  case "$STATUS" in
    Accepted) break ;;
    Invalid|Rejected)
      xcrun notarytool log "$SUBMISSION_ID" "${AUTH[@]}" >&2 || true
      exit 1 ;;
  esac
  if [ "$(date +%s)" -ge "$DEADLINE" ]; then
    echo "Notarization of $LABEL still '$STATUS' after ${MAX_MINUTES} min (submission $SUBMISSION_ID)." >&2
    echo "Check later with: xcrun notarytool info $SUBMISSION_ID" >&2
    exit 1
  fi
  sleep "$POLL"
done
