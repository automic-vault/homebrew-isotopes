#!/bin/bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/build-isotopes-test.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT

mkdir -p "$fixture/bin" "$fixture/clones/doctl"
git -C "$fixture/clones/doctl" init --quiet
git -C "$fixture/clones/doctl" remote add origin https://example.invalid/doctl.git

# Exercise direct invocation without requesting real credentials in CI.
cat >"$fixture/bin/bru" <<'EOF'
#!/bin/bash
set -eu
[[ "$1" == run ]]
shift
export BRU_RUN=1
exec /bin/bash "$@"
EOF
chmod +x "$fixture/bin/bru"

# shellcheck disable=SC2016
printf '%s\n' \
  '#!/bin/bash' \
  'set -euo pipefail' \
  'if [[ "$1 $2" == "repo list" ]]; then' \
  '  printf "doctl\ngcloud\n"' \
  'elif [[ "$1" == api && "${!#}" == "/repos/automic-vault/doctl" ]]; then' \
  '  echo '\''{"parent":{"full_name":"digitalocean/doctl","default_branch":"main"},"default_branch":"main"}'\''' \
  'elif [[ "$1" == api && "${!#}" == "/repos/automic-vault/gcloud" ]]; then' \
  '  echo '\''{"parent":null,"default_branch":"main"}'\''' \
  'elif [[ "$1" == api && "${!#}" == "/repos/digitalocean/doctl/releases/latest" ]]; then' \
  '  echo "irnbru: approved" >&2' \
  '  echo '\''{"tag_name":"v1.177.0","html_url":"https://example.invalid/v1.177.0"}'\''' \
  'elif [[ "$1 $2" == "release view" ]]; then' \
  '  exit 1' \
  'else' \
  '  echo "unexpected gh invocation: $*" >&2' \
  '  exit 1' \
  'fi' >"$fixture/bin/gh"
chmod +x "$fixture/bin/gh"

printf '%s\n' \
  '#!/bin/bash' \
  'echo '\''{"version":"592.0.0"}'\''' >"$fixture/bin/curl"
chmod +x "$fixture/bin/curl"

set +e
output="$(
  PATH="$fixture/bin:$PATH" \
    bash "$repo_root/Scripts/build-isotopes.sh" \
      --dry-run \
      --clone-root "$fixture/clones" \
      --repo doctl 2>&1
)"
status=$?
set -e

printf '%s\n' "$output"
[[ "$status" -eq 75 ]]
grep -Fq 'CONTROLLING AGENT ACTION REQUIRED' <<<"$output"
grep -Fq 'Latest upstream release tag: v1.177.0' <<<"$output"
grep -Fq 'Missing file:' <<<"$output"
grep -Fq 'Then retry discovery with:' <<<"$output"
grep -Fq '&& bru run ' <<<"$output"
if grep -Fq 'Skipping automic-vault/doctl' <<<"$output"; then
  echo "missing manifests must not be reported as successful skips" >&2
  exit 1
fi

output="$(
  PATH="$fixture/bin:$PATH" \
    bash "$repo_root/Scripts/build-isotopes.sh" \
      --dry-run \
      --clone-root "$fixture/empty-clones" \
      --repo doctl 2>&1
)"

printf '%s\n' "$output"
grep -Fq 'Would check automic-vault.yml after cloning automic-vault/doctl' <<<"$output"
grep -Fq 'Would rebase main onto upstream tag v1.177.0' <<<"$output"
[[ ! -e "$fixture/empty-clones/doctl" ]]

mkdir -p "$fixture/clones/gcloud"
git -C "$fixture/clones/gcloud" init --quiet
git -C "$fixture/clones/gcloud" remote add origin https://example.invalid/gcloud.git
printf 'name: isotope:gcloud\nbuild: echo unused\n' >"$fixture/clones/gcloud/automic-vault.yml"

output="$(
  PATH="$fixture/bin:$PATH" \
    bash "$repo_root/Scripts/build-isotopes.sh" \
      --dry-run \
      --clone-root "$fixture/clones" \
      --repo gcloud 2>&1
)"

printf '%s\n' "$output"
grep -Fq 'New upstream release for automic-vault/gcloud: Google Cloud CLI source archive v592.0.0' <<<"$output"
grep -Fq 'Would stop for the controlling agent to review the official source archive for v592.0.0' <<<"$output"
if grep -Fq 'not a GitHub fork' <<<"$output"; then
  echo "gcloud must use the standalone source-archive path" >&2
  exit 1
fi
