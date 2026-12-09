#!/bin/sh
set -eu

repo_root=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/ai-server-setup.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT

cp "$repo_root/setup.sh" "$work_dir/setup.sh"
cat > "$work_dir/getent" <<'EOF'
#!/bin/sh
[ "$#" -eq 2 ] && [ "$1" = group ] && [ "$2" = render ] || exit 1
case $GROUP_RESULT in
  valid) printf 'render:x:105:\n' ;;
  missing) exit 2 ;;
  empty) printf 'render:x::\n' ;;
  invalid) printf 'render:x:not-a-gid:\n' ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$work_dir/getent"

run_setup() {
  (cd / && GROUP_RESULT=$1 PATH="$work_dir:$PATH" sh "$work_dir/setup.sh" >/dev/null)
}

expect_failure() {
  if output=$(run_setup "$1" 2>&1); then
    echo "Expected setup to fail for $1." >&2
    exit 1
  fi
  case $output in
    *"$2"*) ;;
    *) echo "Unexpected error for $1: $output" >&2; exit 1 ;;
  esac
}

run_setup valid
grep -qx 'RENDER_GID=105' "$work_dir/.env"
grep -qE '^LLAMA_API_KEY=[0-9a-f]{48}$' "$work_dir/.env"
[ -d "$work_dir/models" ] || { echo "Setup did not create models/." >&2; exit 1; }

# a second run must refuse and leave .env untouched
before=$(cat "$work_dir/.env")
expect_failure valid '.env already exists'
after=$(cat "$work_dir/.env")
[ "$before" = "$after" ] || { echo "Setup modified an existing .env." >&2; exit 1; }
rm "$work_dir/.env"

for result in missing empty invalid; do
  case $result in
    missing) expected_error='could not find the render group' ;;
    *) expected_error='invalid GID' ;;
  esac
  expect_failure "$result" "$expected_error"
  if [ -e "$work_dir/.env" ] || [ -L "$work_dir/.env" ]; then
    echo "Setup created .env for $result." >&2
    exit 1
  fi
done

echo "Setup tests passed."
