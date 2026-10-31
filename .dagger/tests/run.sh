#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bench=/Users/chief/Studio/Scratch/dagger-proof/src/AgentBar
heavy() {
  while true; do
    load=$(uptime)
    printf '%s\n' "$load"
    five=$(printf '%s\n' "$load" | sed -E 's/.*load averages?: [0-9.]+[, ]+([0-9.]+).*/\1/')
    if awk -v load="$five" 'BEGIN { exit !(load / 12 <= 1.5) }'; then break; fi
    sleep 60
  done
  dagger call "$@"
}
expect_failure() {
  if heavy "$@"; then
    echo 'Expected Dagger call to fail' >&2
    exit 1
  fi
}
head=$(git -C "$bench" rev-parse HEAD)
base=$(git -C "$bench" rev-parse HEAD^)
heavy changes --source="$bench" --base="$base" --head="$head"
heavy changes --source="$bench" --base=000000 --head="$head" --draft=true
heavy changes --source="$bench" --base=deadbeef --head="$head"
heavy release-policy --source="$bench"
args=success,success,true,success,false,true,success,success,true,true
heavy verify-jobs --source="$bench" --args="$args"
copy=$(mktemp -d "${TMPDIR:-/tmp}/AgentBar-dagger.XXXXXX")
trap 'rm -rf "$copy"' EXIT
cp -R "$bench/." "$copy/"
python3 - "$copy" <<'PY'
import pathlib
import sys
path = pathlib.Path(sys.argv[1]) / '.github/scripts/test_release.py'
text = path.read_text()
assert 'self.assertEqual(' in text
text = text.replace('self.assertEqual(', 'self.assertNotEqual(', 1)
path.write_text(text)
PY
expect_failure release-policy --source="$copy"
expect_failure verify-jobs --source="$bench" \
  --args=failure,success,true,success,false,true,success,success,true,true
echo 'All Dagger proof checks passed'
