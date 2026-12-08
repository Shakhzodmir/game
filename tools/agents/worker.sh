#!/bin/bash
# worker.sh <name> <worktree dir (bash path)> <prompt file> <model> <budget usd>
# Runs one headless Claude Code worker on the producer's API key (a variable in the Windows user environment:
# WORKER_KEY_VAR names it, default WORKER_API_KEY; the second account is WORKER_API_KEY_2, saved by
# tools/agents/set_worker_key.ps1). The key is read into the worker's process only and never printed.
name="$1"; dir="$2"; prompt="$3"; model="$4"; budget="$5"
out="${WORKER_OUT_DIR:-${TMPDIR:-/tmp}}/$name.json"
keyvar="${WORKER_KEY_VAR:-WORKER_API_KEY}"
case "$keyvar" in WORKER_API_KEY|WORKER_API_KEY_[0-9]) ;; *) echo "BAD KEY VARIABLE"; exit 3 ;; esac
K=$(powershell.exe -NoProfile -Command "[Environment]::GetEnvironmentVariable('$keyvar','User')" | tr -d '\r\n')
[ -z "$K" ] && { echo "NO KEY ($keyvar)"; exit 3; }
for v in $(env | grep -E '^(CLAUDE|ANTHROPIC)' | cut -d= -f1); do unset $v; done
cd "$dir" || exit 4
export PATH="/usr/bin:/mingw64/bin:$PATH:$(cygpath -u "$LOCALAPPDATA")/Programs/LuaJIT/bin"   # Git tools first: Windows find.exe/sort.exe break the test runner
export PYTHONIOENCODING=utf-8
ANTHROPIC_API_KEY="$K" claude -p "$(cat "$prompt")" --output-format json --model "$model" \
  --permission-mode acceptEdits --allowedTools "Bash Read Edit Write Glob Grep" \
  --max-budget-usd "$budget" > "$out" 2> "$out.err"
code=$?
python - "$out" <<'P'
import sys,json
t=open(sys.argv[1],encoding='utf-8',errors='replace').read()
try:
    d=json.loads(t.strip().splitlines()[-1])
    print('WORKER DONE is_error=%s subtype=%s cost=$%.2f turns=%s' % (d.get('is_error'),d.get('subtype'),d.get('total_cost_usd') or 0,d.get('num_turns')))
    print('--- REPORT ---'); print(d.get('result') or '')
except Exception as e:
    print('WORKER OUTPUT NOT JSON:',t[-1500:])
P
exit $code
