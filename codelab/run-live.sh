#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
# Run the codelab as a reader would: a fresh clone, every Bash block in one shell, in order.
# Then check that each printed output line in the lab appears in the real output, in order.
# Usage: bash codelab/run-live.sh REPO BRANCH GUEST1 GUEST2 GUEST3 OUTDIR
# The three guest names replace the lab's own names, so the run cannot touch a machine in use.
# The package install line becomes a check that each package is installed (no sudo prompt).
# The clone line takes BRANCH in place of main, so a branch can be checked before it merges.
# LAB_LAST_BLOCK=N runs only blocks 1 to N (the boot block uses a fixed machine name).
set -uo pipefail
if [[ $# != 6 ]]; then
    echo 'Usage: run-live.sh REPO BRANCH GUEST1 GUEST2 GUEST3 OUTDIR' >&2
    exit 2
fi
repo=$1 branch=$2 out=$6
for name in "$3" "$4" "$5"; do
    [[ $name =~ ^piper-voice-qnx-[a-z0-9-]{1,20}$ ]] || { echo "Bad guest name: $name" >&2; exit 2; }
done
lab_rel=codelab/make-a-qnx-device-speak-and-make-sure-the-alarm-is-never-late/make-a-qnx-device-speak-and-make-sure-the-alarm-is-never-late.md
mkdir -p "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/piper-lab.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
git clone -q --branch "$branch" "$repo" "$work/source" || exit 1
commit=$(git -C "$work/source" rev-parse --short HEAD)

python3 - "$work/source/$lab_rel" "$work/lab.sh" "$work/expected.txt" "$3" "$4" "$5" "$branch" <<'PY' || exit 1
import re, sys
lab, script, expected, g1, g2, g3, branch = sys.argv[1:]
text = open(lab, encoding="utf-8").read()
blocks = re.findall(r"(?ms)^```(bash|text)\n(.*?)^```\s*$", text)
bash = [body for kind, body in blocks if kind == "bash"]
last = int(__import__("os").environ.get("LAB_LAST_BLOCK", "0") or 0)
if last:
    bash = bash[:last]
shown = [body for kind, body in blocks if kind == "text"]
names = {"piper-voice-qnx-g31": g1, "piper-voice-qnx-g32": g2, "piper-voice-qnx-g33": g3}
apt = re.compile(r"(?m)^sudo apt install -y (.+)$")
def fix(body):
    for old, new in names.items():
        body = body.replace(old, new)
    body = body.replace("git clone --branch main ", f"git clone --branch {branch} ")
    return apt.sub(lambda m: "dpkg -s " + m[1] + " >/dev/null", body)
with open(script, "w", encoding="utf-8", newline="\n") as f:
    f.write("set -o pipefail\n")
    for i, body in enumerate(bash, 1):
        f.write(f'echo "=== lab block {i} of {len(bash)}"\n{fix(body)}\n')
    f.write('echo "=== lab finished"\n')
with open(expected, "w", encoding="utf-8", newline="\n") as f:
    for body in shown:
        for line in body.splitlines():
            if line.strip() and line.strip() != "[Output cut.]":
                f.write(fix(line) + "\n")
print(f"{len(bash)} Bash blocks, {len(shown)} output blocks")
PY

cd "$work"
if [[ -n ${LAB_DRY:-} ]]; then
    cat lab.sh
    echo '--- shown output lines'
    cat expected.txt
    exit 0
fi
start=$(date +%s)
PIPER_REPO=$repo bash lab.sh >"$out/output.txt" 2>&1
status=$?
minutes=$(( ($(date +%s) - start + 59) / 60 ))

python3 - "$work/expected.txt" "$out/output.txt" >"$out/compare.txt" <<'PY'
import re, sys
# The lab says these two lines carry counts that vary from run to run. Only their numbers may differ.
VARIES = (re.compile(r"PASS request 701: \d+ blocks, \d+ samples, DONE"), re.compile(r"PASS saved Hello to a mono WAV file with \d+ frames"))
def same(a, b):
    a, b = a.strip(), b.strip()
    if a == b:
        return True
    return any(v.fullmatch(a) and v.fullmatch(b) for v in VARIES)
want = [l.rstrip("\n") for l in open(sys.argv[1], encoding="utf-8")]
got = [l.rstrip("\r\n") for l in open(sys.argv[2], encoding="utf-8", errors="replace")]
i = 0
missing = 0
for line in want:
    j = i
    while j < len(got) and not same(got[j], line):
        j += 1
    if j == len(got):
        missing += 1
        print("MISSING " + line)
    else:
        i = j + 1
        print("FOUND   " + line)
        if got[j].strip() != line.strip():
            # A count that varies: show the line this run really printed.
            print("  actual " + got[j].strip())
print(f"{len(want) - missing} of {len(want)} shown output lines found in order")
sys.exit(1 if missing else 0)
PY
compare=$?
{
    echo "Codelab live run, commit $commit, guests $3 $4 $5, $(date '+%d %b %Y'), $minutes minutes."
    echo "Lab exit status $status. Output comparison exit status $compare."
    tail -1 "$out/compare.txt"
} | tee "$out/summary.txt"
(( status == 0 && compare == 0 ))
