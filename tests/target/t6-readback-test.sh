#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
mkdir -p build
fixture=$(mktemp -d "$root/build/t6-readback.XXXXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
export T6_FIXTURE="$fixture"
export WHISPER_CLI="$fixture/readback"
export WHISPER_MODEL="$fixture/ggml-small.en.bin"
touch "$WHISPER_MODEL"

python3 - "$fixture" <<'PY'
from pathlib import Path
import struct
import sys
import wave

folder = Path(sys.argv[1])
(folder / 'captured').mkdir()
with wave.open(str(folder / 'captured/1.wav'), 'wb') as audio:
    audio.setparams((1, 2, 16000, 0, 'NONE', 'not compressed'))
    audio.writeframes(struct.pack('<h', 512) * 16000)
for i in range(2, 51):
    (folder / 'captured' / f'{i}.wav').hardlink_to(folder / 'captured/1.wav')
numbers = 'one two three four five six seven eight nine ten'.split()
sentences = [f'I have {a} red {b} bags.' for a in numbers[:5] for b in numbers]
(folder / 'sentences.txt').write_text('\n'.join(sentences) + '\n')
PY

cat >"$WHISPER_CLI" <<'PY'
#!/usr/bin/env python3
from pathlib import Path
import os
import sys

args = sys.argv[1:]
fixture = Path(os.environ['T6_FIXTURE'])
with (fixture / 'calls').open('a') as log:
    log.write('run\n')
assert args[args.index('-m') + 1] == os.environ['WHISPER_MODEL']
files = [Path(arg) for arg in args if arg.endswith('.wav')]
assert len(files) == 50, f'expected 50 audio files, found {len(files)}'
sentences = (fixture / 'sentences.txt').read_text().splitlines()
sentences[0] = sentences[0].replace(' red', '')
sentences[1] = sentences[1].replace(' red', ' big red')
sentences[2] = sentences[2].replace(' red', ' blue')
for i in range(int(os.environ.get('T6_EXTRA_ERRORS', '0'))):
    sentences[i + 3] = sentences[i + 3].replace(' red', ' blue')
for file, text in zip(files, sentences):
    file.with_suffix('.wav.txt').write_text(text + '\n')
PY
chmod +x "$WHISPER_CLI"

status=0
bash tests/target/listen.sh --batch "$fixture" >"$fixture/pass.log" 2>&1 || status=$?
cat "$fixture/pass.log"
[[ $status == 0 ]] || { echo "FAIL T6b batch returned $status, expected 0"; exit 1; }
grep -Fq 'word error rate 1.00 % (3 of 300). 47 of 50 sentences word perfect' "$fixture/pass.log"
[[ $(wc -l <"$fixture/calls") == 1 ]]
echo 'PASS T6b counts a deletion, insertion and substitution in one readback run'

status=0
T6_EXTRA_ERRORS=12 bash tests/target/listen.sh --batch "$fixture" >"$fixture/fail.log" 2>&1 || status=$?
cat "$fixture/fail.log"
[[ $status == 1 ]]
grep -Fq 'word error rate 5.00 % (15 of 300). 35 of 50 sentences word perfect' "$fixture/fail.log"
[[ $(wc -l <"$fixture/calls") == 2 ]]
echo 'PASS T6b rejects exactly 5 percent with no retry'
