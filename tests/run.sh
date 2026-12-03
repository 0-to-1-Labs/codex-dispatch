#!/usr/bin/env bash
# Shim-based tests for skills/codex-dispatch/dispatch.sh. A fake `codex` is put
# first on PATH, so nothing reaches OpenAI and no API key is needed.
#
# Usage: tests/run.sh            (exit 0 when every test passes)
# shellcheck disable=SC2016  # single-quoted bash -c bodies are intentional
set -u
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../skills/codex-dispatch/dispatch.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/codex-dispatch-tests.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/repo" "$work/norepo" "$work/out"
ln -s "$here/fake-codex" "$work/bin/codex"
git -C "$work/repo" init -q
repo_real="$(cd "$work/repo" && pwd -P)"

pass=0; fail=0
ok()   { pass=$((pass+1)); }
bad()  { fail=$((fail+1)); echo "FAIL: $1" >&2; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/    /' >&2; }
check() { # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then ok; else bad "$name" "${err:-}"; fi
}

# run [--cwd <dir>] [VAR=value ...] -- <dispatch args...>
# Runs dispatch.sh under the fake codex. Sets: status, err (stderr), argsfile.
run() {
  local cwd="$work/repo" envs=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --cwd) cwd="$2"; shift 2 ;;
      --) shift; break ;;
      *) envs+=("$1"); shift ;;
    esac
  done
  argsfile="$work/args.$$"
  rm -f "$argsfile"
  err="$(cd "$cwd" && env -i HOME="$HOME" PATH="$work/bin:/usr/bin:/bin" TMPDIR="$work" \
        FAKE_CODEX_ARGS="$argsfile" ${envs[@]+"${envs[@]}"} \
        bash "$script" --dir "$work/out" "$@" 2>&1 </dev/null)"
  status=$?
}
runh() { # same as run, but the prompt comes on stdin (heredoc path)
  local cwd="$work/repo" envs=() prompt="$1"; shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --cwd) cwd="$2"; shift 2 ;;
      --) shift; break ;;
      *) envs+=("$1"); shift ;;
    esac
  done
  argsfile="$work/args.$$"
  rm -f "$argsfile"
  err="$(cd "$cwd" && printf '%s' "$prompt" | env -i HOME="$HOME" PATH="$work/bin:/usr/bin:/bin" TMPDIR="$work" \
        FAKE_CODEX_ARGS="$argsfile" ${envs[@]+"${envs[@]}"} \
        bash "$script" --dir "$work/out" "$@" 2>&1)"
  status=$?
}
has()  { grep -qF -- "$1" <<<"$err"; }
lacks() { ! grep -qF -- "$1" <<<"$err"; }
argline() { grep -qxF -- "$1" "$argsfile" 2>/dev/null; }
arg_after() { # arg_after <flag> <value>: argv has <flag> followed by <value>
  awk -v f="$1" -v v="$2" 'prev==f && $0==v {found=1} {prev=$0} END {exit !found}' "$argsfile" 2>/dev/null
}

echo "== variant map"
run -- sol hi;    check "sol maps to gpt-6.2-sol"     arg_after -m gpt-6.2-sol
check "sol exit 0" [ "$status" = 0 ]
run -- astra hi;  check "astra maps to gpt-6.2-astra" arg_after -m gpt-6.2-astra
run -- luna hi;   check "luna maps to gpt-6-luna"     arg_after -m gpt-6-luna
run -- terra hi;  check "terra maps to gpt-6.1-terra" arg_after -m gpt-6.1-terra
check "terra exit 0" [ "$status" = 0 ]
check "info line names the model" has "model=gpt-6.1-terra"
run -- --model gpt-6.1-sol hi;   check "--model bypasses the map" arg_after -m gpt-6.1-sol
run -- --model gpt-6-astra sol hi; check "--model wins over a variant" arg_after -m gpt-6-astra
run CODEX_MODEL=gpt-6-astra -- hi; check "CODEX_MODEL bypasses the map" arg_after -m gpt-6-astra
run -- --model gpt-6.2-sol -- -starts-with-dash; check "prompt may start with - after --" argline "-starts-with-dash"
run -- mars hi
check "unknown variant exits 2" [ "$status" = 2 ]
check "unknown variant message lists terra" has "expected sol|astra|luna|terra"
run --
check "no variant prints usage" [ "$status" = 2 ]
check "usage lists terra" has "<sol|astra|luna|terra>"

echo "== version check"
run FAKE_CODEX_VERSION=0.159.2 -- sol hi
check "0.159.2 is rejected" [ "$status" = 2 ]
check "message names the installed version" has "codex CLI 0.159.2 is too old"
check "message names the required version" has "needs 0.171.0 or later"
check "message suggests codex update" has "codex update"
check "rejected run never calls codex exec" [ ! -e "$argsfile" ]
run FAKE_CODEX_VERSION=0.170.9 -- sol hi;  check "0.170.9 is rejected" [ "$status" = 2 ]
run FAKE_CODEX_VERSION=0.171.0 -- sol hi;  check "0.171.0 is accepted" [ "$status" = 0 ]
run FAKE_CODEX_VERSION=0.173.0 -- sol hi;  check "0.173.0 is accepted" [ "$status" = 0 ]
check "info line reports the codex version" has "codex=0.173.0"
run FAKE_CODEX_VERSION=1.0.0 -- sol hi;    check "1.0.0 is accepted" [ "$status" = 0 ]
run FAKE_CODEX_VERSION=0.175.0-alpha.14 -- sol hi; check "pre-release 0.175.0-alpha.14 is accepted" [ "$status" = 0 ]
run FAKE_CODEX_VERSION=unknown -- sol hi
check "unparseable version warns and continues" [ "$status" = 0 ]
check "unparseable version warning text" has "cannot parse 'codex --version'"

echo "== auth preflight"
run FAKE_CODEX_LOGGED_IN=0 -- sol hi
check "not logged in, no key: exits 2" [ "$status" = 2 ]
check "not logged in message mentions codex login" has "run 'codex login'"
check "not logged in message mentions CODEX_API_KEY" has "CODEX_API_KEY"
run FAKE_CODEX_LOGGED_IN=0 CODEX_API_KEY=sk-test-SECRET-123 -- sol hi
check "CODEX_API_KEY satisfies the preflight" [ "$status" = 0 ]
check "api-key auth is reported" has "auth=api-key"
check "the key is never printed" lacks "SECRET"
run -- sol hi; check "login auth is reported" has "auth=login"
err="$(cd "$work/repo" && env -i HOME="$HOME" PATH="/usr/bin:/bin" bash "$script" --dir "$work/out" sol hi 2>&1 </dev/null)"; status=$?
check "missing codex exits 127" [ "$status" = 127 ]

echo "== sandbox"
run -- sol hi;      check "default sandbox is read-only" arg_after -s read-only
check "default run prints no WRITE MODE banner" lacks "WRITE MODE"
run -- --rw sol hi; check "--rw selects workspace-write" arg_after -s workspace-write
check "--rw prints WRITE MODE banner" has "WRITE MODE"
run CODEX_SANDBOX=workspace-write -- sol hi; check "CODEX_SANDBOX=workspace-write works" arg_after -s workspace-write
run CODEX_SANDBOX=danger-full-access -- sol hi
check "danger-full-access is refused without the opt-in" [ "$status" = 2 ]
check "refusal names CODEX_DISPATCH_ALLOW_FULL_ACCESS" has "CODEX_DISPATCH_ALLOW_FULL_ACCESS=1"
run CODEX_SANDBOX=danger-full-access CODEX_DISPATCH_ALLOW_FULL_ACCESS=1 -- sol hi
check "danger-full-access runs with the opt-in" arg_after -s danger-full-access
check "danger-full-access warns" has "WARNING: danger-full-access"
run -- sol hi; check "approval_policy=never is passed" argline "approval_policy=never"
run CODEX_SANDBOX=bogus -- sol hi; check "unknown sandbox is refused" [ "$status" = 2 ]

echo "== git repository rule"
run --cwd "$work/norepo" -- sol hi
check "read-only outside a repo runs" [ "$status" = 0 ]
check "read-only outside a repo passes --skip-git-repo-check" argline "--skip-git-repo-check"
run --cwd "$work/norepo" -- --rw sol hi
check "write mode outside a repo is refused" [ "$status" = 2 ]
check "refusal explains why" has "not inside a git repository"
run -- sol hi; check "inside a repo no --skip-git-repo-check" bash -c '! grep -qxF -- --skip-git-repo-check "$1"' _ "$argsfile"

echo "== options"
run -- --effort high sol hi;  check "--effort passes model_reasoning_effort" argline "model_reasoning_effort=high"
run -- --effort turbo sol hi; check "bad --effort is refused" [ "$status" = 2 ]
run CODEX_REASONING=max -- sol hi; check "CODEX_REASONING fallback" argline "model_reasoning_effort=max"
run -- --timeout abc sol hi;  check "bad --timeout is refused" [ "$status" = 2 ]
run -- --bogus sol hi;        check "unknown option is refused" [ "$status" = 2 ]
run -- sol "   ";             check "blank prompt is refused" [ "$status" = 2 ]
check "blank prompt message" has "empty prompt"
printf 'from a file\n' > "$work/prompt.txt"
run -- --prompt-file "$work/prompt.txt" sol; check "--prompt-file supplies the prompt" argline "from a file"
run -- --prompt-file "$work/missing.txt" sol; check "missing --prompt-file is refused" [ "$status" = 2 ]
runh 'line one $HOME `id` "quoted"
line two' -- sol
check "heredoc prompt reaches codex verbatim" bash -c 'grep -qF -- "line one \$HOME \`id\` \"quoted\"" "$1" && grep -qxF "line two" "$1"' _ "$argsfile"
run -- sol hi; check "-C passes the cwd" arg_after -C "$repo_real"

echo "== output files"
run -- sol hi
raw="$(sed -n 's/^CODEX_RAW_LOG=//p' <<<"$err")"; final="$(sed -n 's/^CODEX_FINAL_MSG=//p' <<<"$err")"
check "CODEX_RAW_LOG is printed" [ -n "$raw" ]
check "raw log exists and holds the trace" bash -c '[ -s "$1" ] && grep -q "fake codex trace" "$1"' _ "$raw"
check "final message exists" bash -c '[ -s "$1" ]' _ "$final"
check "final message is passed with -o" arg_after -o "$final"
check "files are mode 600" bash -c '[ "$(stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1")" = 600 ]' _ "$raw"
check "file names carry the variant" bash -c '[[ "$1" == */codex-sol-* ]]' _ "$raw"
check "CODEX_EXIT=0 is printed" has "CODEX_EXIT=0"
run -- --model gpt-6.1-sol hi; check "custom model files are labelled custom" bash -c 'grep -q "CODEX_RAW_LOG=.*/codex-custom-" <<<"$1"' _ "$err"
mkdir "$work/ro" && chmod 500 "$work/ro"
err="$(cd "$work/repo" && env -i HOME="$HOME" PATH="$work/bin:/usr/bin:/bin" bash "$script" --dir "$work/ro/sub" sol hi 2>&1 </dev/null)"; status=$?
check "unwritable --dir is refused" [ "$status" = 2 ]

echo "== exit status and timeout"
run FAKE_CODEX_EXIT=3 -- sol hi
check "codex failure status is propagated" [ "$status" = 3 ]
check "failure prints CODEX_EXIT=3" has "CODEX_EXIT=3"
check "failure prints the log tail" has "last lines of the log"
run FAKE_CODEX_SLEEP=5 -- --timeout 1 sol hi
check "timeout exits 124" [ "$status" = 124 ]
check "timeout prints CODEX_EXIT=124" has "CODEX_EXIT=124"
check "timeout message" has "timed out after 1s"

echo
echo "passed=$pass failed=$fail total=$((pass+fail))"
[ "$fail" = 0 ]
