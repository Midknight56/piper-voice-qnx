#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -f qvoice-model ]]; then
    echo 'FAIL voice tool: command missing'
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat >"$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
exit 42
STUB
chmod +x "$tmp/bin/curl"
export PATH="$tmp/bin:$PATH" CALLS="$tmp/calls"
bash qvoice-model info en_US-joe-medium >"$tmp/info"
grep -q 'Licence: CC0' "$tmp/info"
grep -q 'Source: https://github.com/OHF-Voice/voice-datasets' "$tmp/info"
[[ ! -e $CALLS ]]
if bash qvoice-model download en_US-amy-medium "$tmp/models" >"$tmp/blocked" 2>&1; then exit 1; fi
grep -q -- '--force' "$tmp/blocked"
[[ ! -e $CALLS && ! -e $tmp/models ]]
if bash qvoice-model download --force en_US-amy-medium "$tmp/models" >"$tmp/forced" 2>&1; then exit 1; fi
grep -q 'Licence: unclear' "$tmp/forced"
grep -q 'Source: https://github.com/MycroftAI/mimic3-voices' "$tmp/forced"
grep -q 'en_US-amy-medium.onnx' "$CALLS"
[[ -z $(find "$tmp/models" -mindepth 1 -print -quit) ]]
echo 'PASS voice info, unclear licence refusal and explicit force'
