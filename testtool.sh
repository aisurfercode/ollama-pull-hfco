#!/usr/bin/env bash
# testool.sh — run locally before pushing: ./testool.sh [--pull]

PASS=0
FAIL=0
ok()   { echo "  ✓ $1"; PASS=$((PASS+1)); }
fail() { echo "  ✗ $1" >&2; FAIL=$((FAIL+1)); }

echo "══ ollama-pull-hfco — pre-push tests ══"
echo ""

# ─── 1. Syntax ───
echo "▶ 1. Syntax"
if bash -n ollama-pull-hfco.sh 2>&1; then
  ok "bash -n passed"
else
  fail "syntax error"
fi
echo ""

# ─── 2. ShellCheck ───
echo "▶ 2. ShellCheck"
if command -v shellcheck &>/dev/null; then
  if shellcheck --severity=warning --shell=bash ollama-pull-hfco.sh testtool.sh 2>&1; then
    ok "clean"
  else
    fail "issues found"
  fi
else
  echo "  ⚠ shellcheck not installed"
fi
echo ""

# ─── 3. Ref parsing ───
echo "▶ 3. Ref parsing"
test_parse() {
  local input="$1" want_repo="$2" want_tag="$3"
  local U="${input#hf.co/}"; U="${U#huggingface.co/}"
  local TAG REPO
  if [[ "$U" == *:* ]]; then TAG="${U##*:}"; REPO="${U%:*}"; else TAG="Q4_K_M"; REPO="$U"; fi
  if [[ "$REPO" == "$want_repo" && "$TAG" == "$want_tag" ]]; then
    ok "$input → $REPO:$TAG"
  else
    fail "$input → got $REPO:$TAG, want $want_repo:$want_tag"
  fi
}
test_parse "hf.co/user/repo:Q4_K_M" "user/repo" "Q4_K_M"
test_parse "hf.co/user/repo" "user/repo" "Q4_K_M"
test_parse "huggingface.co/org/repo:Q5_K_S" "org/repo" "Q5_K_S"
test_parse "hf.co/org/sub/repo:Q8_0" "org/sub/repo" "Q8_0"
echo ""

# ─── 4. Token detection ───
echo "▶ 4. Token"
TOKEN_FILE=""
if [[ -f "$HOME/.config/huggingface/token" ]]; then
  TOKEN_FILE="$HOME/.config/huggingface/token"
elif [[ -f "$HOME/.cache/huggingface/token" ]]; then
  TOKEN_FILE="$HOME/.cache/huggingface/token"
fi
if [[ -n "$TOKEN_FILE" ]]; then
  ok "found at $TOKEN_FILE ($(wc -c < "$TOKEN_FILE") bytes)"
else
  echo "  ⚠ no token file (public repos only)"
fi
echo ""

# ─── 5. Models dir detection ───
echo "▶ 5. Models dir"
PID=$(systemctl show ollama -p MainPID --value 2>/dev/null || true)
if [[ -n "$PID" && "$PID" != "0" && -r "/proc/$PID/environ" ]]; then
  MD=$(tr '\0' '\n' < "/proc/$PID/environ" | grep '^OLLAMA_MODELS=' | cut -d= -f2-)
  if [[ -n "$MD" ]]; then
    ok "detected: $MD"
    [[ -d "$MD/blobs" ]] && ok "blobs/ exists" || fail "blobs/ missing"
  else
    echo "  ⚠ OLLAMA_MODELS not in env (will use fallback)"
  fi
else
  echo "  ⚠ cannot read process env (run as root to test this path)"
fi
echo ""

# ─── 6. HF API contract ───
echo "▶ 6. HF Registry API"
M=$(curl -sfL \
  -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
  "https://huggingface.co/v2/bartowski/Llama-3.2-1B-Instruct-GGUF/manifests/Q4_K_M" 2>/dev/null)
if [[ -n "$M" ]]; then
  echo "$M" | jq -e '.schemaVersion == 2' >/dev/null 2>&1 && ok "schemaVersion" || fail "schemaVersion"
  echo "$M" | jq -e '.config.digest | startswith("sha256:")' >/dev/null 2>&1 && ok "config digest" || fail "config digest"
  L=$(echo "$M" | jq '.layers | length')
  [[ "$L" -ge 1 ]] && ok "$L layer(s)" || fail "no layers"
  D=$(echo "$M" | jq -r '.config.digest')
  CODE=$(curl -sI -o /dev/null -w '%{http_code}' "https://huggingface.co/v2/bartowski/Llama-3.2-1B-Instruct-GGUF/blobs/$D")
  [[ "$CODE" == "200" || "$CODE" == "302" ]] && ok "blob reachable (HTTP $CODE)" || fail "blob HTTP $CODE"
else
  fail "manifest fetch failed (network?)"
fi
echo ""

# ─── 7. aria2c available ───
echo "▶ 7. aria2c"
if command -v aria2c &>/dev/null; then
  ok "$(aria2c --version | head -1)"
else
  echo "  ⚠ aria2c not installed (aria2c path will fail)"
fi
echo ""

# ─── 8. PULL (optional) ───
echo "▶ 8. MODEL pulled from HF (~130 MB)"
if [[ "${1:-}" == "--pull" ]]; then
  echo " Pulling hf.co/edededdy/LittleKedi-tiny-instruct-GGUF:Q8_0 ..."
  if sudo OLLAMA_MODELS="$OLLAMA_MODELS" ./ollama-pull-hfco.sh hf.co/edededdy/LittleKedi-tiny-instruct-GGUF:Q8_0; then
    ok "pull succeeded"
    if ollama list 2>/dev/null | grep -q "hf.co/edededdy/LittleKedi-tiny-instruct-GGUF:Q8_0"; then
      ok "visible in ollama list"
    else
      fail "not in ollama list"
    fi
  else
    fail "pull failed"
  fi
else
  echo "  ⚠ skipped (pass --e2e to run)"
fi
echo ""
# ─── Summary ───
echo "══ $PASS passed, $FAIL failed ══"
if [[ $FAIL -gt 0 ]]; then
  echo "  FIX NEEDED ✗"
elif [[ "${1:-}" == "--pull" ]]; then
  echo " pull verified — safe to push ✓"
else
  echo "  basic sanity ok (run with --pull to verify download path)"
fi
exit $FAIL
