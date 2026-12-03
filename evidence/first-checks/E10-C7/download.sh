#!/usr/bin/env bash
set -euo pipefail

download_dir=$(mktemp -d /tmp/piper-voice-qnx-g2-e10-c7.XXXXXX)
echo "$download_dir"
cd "$download_dir"
root=https://huggingface.co/rhasspy/piper-voices/resolve/670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05/en/en_US
for name in joe kristin; do
  voice=en_US-$name-medium
  for ext in onnx onnx.json; do
    file=$voice.$ext
    url=$root/$name/medium/$file
    curl -fsSL --retry 2 -o "$file" "$url"
    echo "$url"
    wc -c "$file"
    sha256sum "$file"
  done
  python3 -c 'import json, sys; c = json.load(open(sys.argv[1])); print(c["audio"]["sample_rate"], c["phoneme_type"], c["espeak"]["voice"])' "$voice.onnx.json"
done
