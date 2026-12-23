#!/usr/bin/env bash
# selftest-scoped-instance.sh — two instances side by side: the machine's (all
# defaults) and one scoped to a project. A fake `claude` on PATH stands in for
# the model; every script under test is the real one, under a throwaway HOME.
#
# Seen red before being trusted: each case names the mutation that breaks it.
set -uo pipefail
S="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "  ok   — $1"; pass=$((pass+1)); else echo "  FAIL — $1 (expected '$3', got '$2')"; fail=$((fail+1)); fi; }

new_world() {
  W=$(mktemp -d); mkdir -p "$W/home/.claude" "$W/bin" "$W/proj/memoria/claude/Memoria" "$W/proj/memoria/run" "$W/vault/Claude/Memoria"
  echo "PROMPT" | tee "$W/home/.claude/memoria-curator-prompt.md" > "$W/proj/prompt.md"
  printf '{"message":{"role":"user","content":"hi"}}\n' > "$W/t.jsonl"
  cat > "$W/bin/claude" <<'F'
#!/usr/bin/env bash
echo "## today" > "$PWD/Memoria/contexto-reciente.md"; echo "CURATOR: WROTE"
F
  chmod +x "$W/bin/claude"
  PAYLOAD="{\"session_id\":\"s1\",\"cwd\":\"$W/proj\",\"transcript_path\":\"$W/t.jsonl\"}"
}
# Every variable is set or cleared here so the caller's shell cannot leak in.
machine() { echo "$PAYLOAD" | env -i PATH="$W/bin:$PATH" HOME="$W/home" MEMORIA_CURATOR_NOTE_WAIT=1 MEMORIA_LOG="$W/log" MEMORIA_REPO_DIR="$W" MEMORIA_VAULT_ROOT="$W/vault/Claude" "$@"; }
scoped()  { echo "$PAYLOAD" | env -i PATH="$W/bin:$PATH" HOME="$W/home" MEMORIA_CURATOR_NOTE_WAIT=1 MEMORIA_LOG="$W/log" MEMORIA_REPO_DIR="$W" MEMORIA_VAULT_ROOT="$W/proj/memoria/claude" \
            MEMORIA_RUNTIME_DIR="$W/proj/memoria/run" MEMORIA_CURATOR_PROMPT="$W/proj/prompt.md" MEMORIA_CAPTURE=off MEMORIA_DREAM=off "$@"; }
snap() { (cd "$1" && find . -type f -exec md5sum {} + | sort); }
field() { python3 -c "import json,sys; print(json.load(sys.stdin)['hookSpecificOutput']['additionalContext'])"; }

echo "isolation"
new_world; touch "$W/home/.claude/memoria-capture.off"; before=$(snap "$W/home"; snap "$W/vault")
scoped "$S/memoria-curator.sh"; check "the scoped curator writes with the machine switched off" "$(cat "$W/proj/memoria/claude/Memoria/contexto-reciente.md" 2>/dev/null)" "## today"   # mutate: old path in the kill switch
scoped "$S/memoria-load.sh" >/dev/null
check "nothing changes in HOME or in the machine's vault" "$(snap "$W/home"; snap "$W/vault")" "$before"   # mutate: any $HOME/.claude/memoria-curator* path
check "its stamps live in its own directory" "$(ls "$W/proj/memoria/run" | grep -c curator-last)" "2"
machine "$S/memoria-curator.sh"; check "the machine stays off" "$(ls "$W/vault/Claude/Memoria" | wc -l)" "0"

echo "kill switch"
new_world; touch "$W/proj/memoria/run/memoria-capture.off"
scoped "$S/memoria-curator.sh"; check "the scoped switch stops the scoped curator" "$(ls "$W/proj/memoria/claude/Memoria" | wc -l)" "0"

echo "stamps are data"
new_world; evil='a[$(touch '"$W"'/ran)]'
for f in last-s1 last-any; do echo "$evil" > "$W/proj/memoria/run/memoria-curator-$f"; done; echo "s1 $evil" > "$W/proj/memoria/run/memoria-curator-rewake"
PAYLOAD="${PAYLOAD%\}},\"stop_hook_active\":true}"; scoped "$S/memoria-curator.sh" 2>/dev/null
check "a tampered stamp runs nothing" "$(ls "$W/ran" 2>/dev/null | wc -l)" "0"   # mutate: any of the three raw values
check "and it does not stop the curation" "$(cat "$W/proj/memoria/claude/Memoria/contexto-reciente.md" 2>/dev/null)" "## today"

echo "failure"
new_world; printf '#!/bin/sh\nexit 1\n' > "$W/bin/claude"; before=$(snap "$W/home")
scoped "$S/memoria-curator.sh" 2>/dev/null; check "a failed run wakes the session" "$?" "2"
check "its rewake mark stays in its own directory" "$(ls "$W/proj/memoria/run" | grep -c rewake):$([ "$(snap "$W/home")" = "$before" ] && echo clean)" "1:clean"   # mutate: REWAKE_FILE under $HOME

echo "defaults"
new_world; machine "$S/memoria-curator.sh"
check "without the variables the stamps stay in ~/.claude" "$(ls "$W/home/.claude" | grep -c curator-last)" "2"
machine "$S/memoria-capture.sh"; check "capture is on by default" "$(find "$W/vault/Claude/projects" -path '*sessions*' -name '*.md' | wc -l)" "1"
scoped "$S/memoria-capture.sh"; check "MEMORIA_CAPTURE=off writes no note" "$(find "$W/proj/memoria/claude" -path '*sessions*' | wc -l)" "0"

echo "session start"
new_world; python3 -c "print('## old\nx\n## 2026-01-02\n.' + 'ñ' * 3000)" > "$W/proj/memoria/claude/Memoria/contexto-reciente.md"
out=$(scoped "$S/memoria-load.sh"); check "the memory reaches the model" "$(field <<<"$out" | grep -c '^## 2026-01-02')" "1"   # mutate: systemMessage
check "a character cut in half does not break the text" "$(field <<<"$out" | python3 -c "import sys; sys.stdin.buffer.read().decode('utf-8'); print('ok')")" "ok"
close=$(field <<<"$out" | grep -o '</memoria-guardada-[0-9a-f]*>'); check "the memory sits inside its boundary" "$(field <<<"$out" | sed -n "/^<memoria-guardada-/,/^<.memoria-guardada-/p" | grep -c '^## 2026-01-02')" "1"
check "the boundary changes on every run" "$([ -n "$close" ] && [ "$close" != "$(scoped "$S/memoria-load.sh" | field | grep -o '</memoria-guardada-[0-9a-f]*>')" ] && echo yes)" "yes"
python3 -c "print('## 2026-01-02\n' + 'x' * 20000)" > "$W/long"; cp "$W/long" "$W/proj/memoria/claude/Memoria/contexto-reciente.md"
check "the entry never exceeds the hard cap" "$(scoped env MEMORIA_CONTEXT_MAX=999999 "$S/memoria-load.sh" | field | tr -cd x | wc -c | awk '{print ($1 > 7900 && $1 < 8100)}')" "1"
python3 -c "print('## old\nx\n## 2026-01-02\n.' + 'ñ' * 3000)" > "$W/proj/memoria/claude/Memoria/contexto-reciente.md"
small=$(field <<<"$out" | wc -c); big=$(scoped env MEMORIA_CONTEXT_MAX=4000 "$S/memoria-load.sh" | field | wc -c)
check "MEMORIA_CONTEXT_MAX widens the entry by the difference" "$([ $((big-small)) -ge 2490 ] && [ $((big-small)) -le 2510 ] && echo yes)" "yes"
rm "$W/proj/memoria/claude/Memoria/contexto-reciente.md"
check "a first session with no memory still starts" "$(scoped "$S/memoria-load.sh" | field | head -1)" "## Segunda memoria (Obsidian)"
for _ in 1 2 3 4 5; do last=$(scoped "$S/memoria-load.sh" | field); done
check "capture off is not reported as dead" "$(grep -c 'capture (notas' <<<"$last")" "0"
check "a curator that stopped writing is reported" "$(grep -c 'curador (memoria' <<<"$last")" "1"

echo "dream"   # a copy of the scripts, so a fake dream can stand in
new_world; cp -r "$S" "$W/s"; printf '#!/bin/sh\ntouch "%s/dreamt"\n' "$W" > "$W/s/memoria-dream.sh"; chmod +x "$W/s/memoria-dream.sh"
scoped "$W/s/memoria-load.sh" >/dev/null; sleep 1; check "MEMORIA_DREAM=off does not launch it" "$(ls "$W/dreamt" 2>/dev/null | wc -l)" "0"
machine "$W/s/memoria-load.sh" >/dev/null; sleep 1; check "by default it is launched" "$(ls "$W/dreamt" 2>/dev/null | wc -l)" "1"

echo; echo "$pass ok, $fail failed"; [ "$fail" -eq 0 ]
