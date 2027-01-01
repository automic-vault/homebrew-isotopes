#!/bin/bash
# --- irnbru
# policies:
#   gh: write
#   gpg: sign
#   git-ssh: push
# ---
set -euo pipefail

# Older IrnBru runners set only AV_RUN. The helper verifies the live execution.
if [[ -z "${BRU_RUN:-${AV_RUN:-}}" && "${1:-}" != --help && "${1:-}" != -h ]]; then
  exec bru run "$0" "$@"
fi

org="automic-vault"
# Resolve the checkout from the invocation directory when running a snapshot.
repo_root="$(git rev-parse --show-toplevel)"
script_dir="$repo_root/Scripts"
clone_root="${AUTOMIC_VAULT_REPO_CACHE:-${repo_root}/Isotopes}"
only_repo=""
continue_tag=""
dry_run=false
continue_update=false

usage() {
  cat <<'EOF'
Usage: bru bless ./Scripts/build-isotopes.sh
       bru run ./Scripts/build-isotopes.sh [--clone-root PATH] [--repo NAME] [--continue --tag TAG] [--dry-run]

For each automic-vault fork, check the latest upstream GitHub release. The
standalone gcloud repository instead tracks Google's official source archive.
If the isotope does not already have a release for that version, stop with
instructions for the controlling agent. After the agent verifies the isotope
goal, resume with --continue --repo NAME --tag TAG to build and publish
cli-<version>.tgz to the isotope release.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --clone-root)
      clone_root="$2"
      shift 2
      ;;
    --repo)
      only_repo="$2"
      shift 2
      ;;
    --tag)
      continue_tag="$2"
      shift 2
      ;;
    --dry-run)
      dry_run=true
      shift
      ;;
    --continue)
      continue_update=true
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 64
      ;;
  esac
done

if [[ "$continue_update" == true && ( -z "$only_repo" || -z "$continue_tag" ) ]]; then
  echo "--continue requires --repo NAME and --tag TAG" >&2
  exit 64
fi
if [[ "$continue_update" == false && -n "$continue_tag" ]]; then
  echo "--tag requires --continue" >&2
  exit 64
fi

for tool in curl gh git jq ruby brew; do
  command -v "$tool" >/dev/null || {
    echo "Missing required tool: $tool" >&2
    exit 1
  }
done

mkdir -p "$clone_root"

sanitize_version() {
  local version="$1"
  version="${version#refs/tags/}"
  version="${version#v}"
  version="${version//\//-}"
  version="${version// /-}"
  printf '%s\n' "$version"
}

manifest_json() {
  ruby -ryaml -rjson -e '
    puts JSON.generate(YAML.safe_load(File.read(ARGV.fetch(0)), aliases: false) || {})
  ' "$1"
}

manifest_field() {
  manifest_json "$1" | jq -r --arg field "$2" '.[$field] // empty'
}

ensure_codesign_identity() {
  if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    return 0
  fi
  CODESIGN_IDENTITY="$(
    security find-identity -v -p codesigning 2>/dev/null |
      awk -F '"' '/Developer ID Application/ { print $2; exit }'
  )"
  if [[ -z "$CODESIGN_IDENTITY" ]]; then
    CODESIGN_IDENTITY="$(
      security find-identity -v -p codesigning 2>/dev/null |
        awk -F '"' '/Apple Development/ { print $2; exit }'
    )"
  fi
  if [[ -z "$CODESIGN_IDENTITY" ]]; then
    echo "Missing CODESIGN_IDENTITY and no Apple signing identity was found" >&2
    return 1
  fi
  export CODESIGN_IDENTITY
}

ensure_clone() {
  local repo_name="$1"
  local repo_dir="$clone_root/$repo_name"
  local origin_url="git@github.com:$org/$repo_name.git"

  if [[ -d "$repo_dir/.git" ]]; then
    git -C "$repo_dir" remote set-url origin "$origin_url"
    return 0
  fi
  if [[ -e "$repo_dir" ]]; then
    echo "Clone path exists but is not a git repo: $repo_dir" >&2
    return 1
  fi

  echo "Cloning $org/$repo_name"
  if [[ "$dry_run" == true ]]; then
    echo "Would clone $org/$repo_name to $repo_dir"
  else
    git clone "$origin_url" "$repo_dir"
  fi
}

ensure_fork_branch() {
  local repo_name="$1"
  local branch="$2"
  local current_default="$3"
  local repo_dir="$clone_root/$repo_name"
  local current_branch

  if [[ "$dry_run" == true ]]; then
    echo "Would ensure the mirrored branch is $branch"
    return 0
  fi

  if [[ "$(git -C "$repo_dir" rev-parse --is-shallow-repository)" == true ]]; then
    git -C "$repo_dir" fetch --no-tags --depth=2 origin
  else
    git -C "$repo_dir" fetch --no-tags origin
  fi
  current_branch="$(git -C "$repo_dir" branch --show-current || true)"
  if [[ "$current_branch" == "$branch" ]] &&
    git -C "$repo_dir" show-ref --verify --quiet "refs/remotes/origin/$branch" &&
    git -C "$repo_dir" merge-base --is-ancestor "origin/$branch" HEAD &&
    git -C "$repo_dir" diff --quiet &&
    git -C "$repo_dir" diff --cached --quiet &&
    ! git_rebase_in_progress "$repo_dir"; then
    return 0
  fi

  if git -C "$repo_dir" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
    git -C "$repo_dir" checkout -B "$branch" "origin/$branch"
  elif git -C "$repo_dir" show-ref --verify --quiet "refs/remotes/origin/$current_default"; then
    git -C "$repo_dir" push origin "refs/remotes/origin/$current_default:refs/heads/$branch"
    git -C "$repo_dir" fetch --no-tags origin "refs/heads/$branch:refs/remotes/origin/$branch"
    git -C "$repo_dir" checkout -B "$branch" "origin/$branch"
  else
    git -C "$repo_dir" checkout "$(git -C "$repo_dir" branch --show-current)"
    git -C "$repo_dir" branch -M "$branch"
    git -C "$repo_dir" push origin "HEAD:$branch"
  fi
}

set_upstream_remote() {
  local repo_dir="$1"
  local upstream_repo="$2"
  local upstream_url="git@github.com:$upstream_repo.git"

  if git -C "$repo_dir" remote get-url upstream >/dev/null 2>&1; then
    git -C "$repo_dir" remote set-url upstream "$upstream_url"
  else
    git -C "$repo_dir" remote add upstream "$upstream_url"
  fi
}

release_exists() {
  gh release view "$2" --repo "$1" >/dev/null 2>&1
}

release_is_complete() {
  local repo="$1"
  local tag="$2"
  local archive_name="$3"

  gh release view "$tag" --repo "$repo" \
    --json tagName,name,isDraft,isPrerelease,assets | jq -e \
    --arg tag "$tag" --arg archive_name "$archive_name" '
      .tagName == $tag and
      .name == $tag and
      .isDraft == false and
      .isPrerelease == false and
      (.assets | length == 1) and
      .assets[0].name == $archive_name
    ' >/dev/null
}

latest_release_json() {
  local repo="$1"
  local repo_name="$2"
  local response diagnostics

  if [[ "$repo_name" == wrangler ]]; then
    gh api -H "Accept: application/vnd.github+json" \
      "/repos/$repo/releases?per_page=100" | jq -c \
      '[.[] | select(.draft == false and .prerelease == false and (.tag_name | startswith("wrangler@")))] | first // {}'
    return
  fi

  # Credential helpers can write approval notices even on successful requests.
  diagnostics="$(mktemp "${TMPDIR:-/tmp}/isotope-gh.XXXXXX")" || return 1
  if response="$(gh api -H "Accept: application/vnd.github+json" "/repos/$repo/releases/latest" 2>"$diagnostics")"; then
    cat "$diagnostics" >&2
    rm -f "$diagnostics"
    printf '%s\n' "$response"
  elif grep -Fq 'HTTP 404' "$diagnostics"; then
    rm -f "$diagnostics"
    printf '{}\n'
  else
    cat "$diagnostics" >&2
    rm -f "$diagnostics"
    return 1
  fi
}

gcloud_release_json() {
  local version
  version="$(curl -fsSL https://dl.google.com/dl/cloudsdk/channels/rapid/components-2.json | jq -er '.version')"
  jq -cn --arg tag "v$version" \
    --arg url "https://docs.cloud.google.com/sdk/docs/downloads-versioned-archives" \
    '{tag_name: $tag, html_url: $url}'
}

handoff_to_agent() {
  local repo_dir="$1"
  local fork_repo="$2"
  local upstream_repo="$3"
  local tag="$4"
  local rebase_status="$5"
  local resume_command

  printf -v resume_command 'cd %q && bru run %q --clone-root %q --repo %q --continue --tag %q' \
    "$repo_root" "$script_dir/build-isotopes.sh" "$clone_root" "${fork_repo#*/}" "$tag"

  cat >&2 <<EOF
CONTROLLING AGENT ACTION REQUIRED

Verify and, if needed, finish this Automic Vault isotope update:

Fork checkout: $repo_dir
Fork repo: $fork_repo
Upstream repo: $upstream_repo
Upstream release tag: $tag
Rebase exit status: $rebase_status

Work in the fork checkout. If a rebase is in progress, resolve conflicts and
finish it. Then read automic-vault.yml, verify the fork goal is still intact on
top of upstream $tag, and make the smallest fixes needed if upstream changed.
Run the manifest build or the narrowest practical check. Leave the checkout on
the mirrored default branch with no unmerged paths, no rebase/merge/cherry-pick
in progress, and no uncommitted changes.

Then resume the release with:
  $resume_command
EOF
}

handoff_archive_to_agent() {
  local repo_dir="$1"
  local fork_repo="$2"
  local tag="$3"
  local resume_command

  printf -v resume_command 'cd %q && bru run %q --clone-root %q --repo %q --continue --tag %q' \
    "$repo_root" "$script_dir/build-isotopes.sh" "$clone_root" "${fork_repo#*/}" "$tag"

  cat >&2 <<EOF
CONTROLLING AGENT ACTION REQUIRED

Verify this Automic Vault source-archive isotope update:

Isotope checkout: $repo_dir
Isotope repo: $fork_repo
Official Google Cloud CLI version: $tag

Work in the isotope checkout. Verify upstream.json pins that exact version to
Google's immutable Cloud Storage object generation and publisher metadata.
Review the source delta against the prior archive, confirm the isotope's
security goal still holds, and make the smallest necessary fixes. Run the
narrowest practical checks and commit every intentional change. Leave the
checkout on its default branch with no unmerged paths, Git operation, or
uncommitted changes.

Then resume the release with:
  $resume_command
EOF
}

handoff_missing_manifest() {
  local repo_dir="$1"
  local fork_repo="$2"
  local upstream_repo="$3"
  local tag="$4"
  local retry_command

  printf -v retry_command 'cd %q && bru run %q --clone-root %q --repo %q' \
    "$repo_root" "$script_dir/build-isotopes.sh" "$clone_root" "${fork_repo#*/}"

  cat >&2 <<EOF
CONTROLLING AGENT ACTION REQUIRED

Create the missing composable release manifest for this Automic Vault isotope:

Fork checkout: $repo_dir
Fork repo: $fork_repo
Upstream repo: $upstream_repo
Latest upstream release tag: $tag
Missing file: $repo_dir/automic-vault.yml

No rebase or release was attempted. Read the fork history and the canonical
Automic Vault domain language and architecture, recover the isotope's existing
security goal, and add the smallest automic-vault.yml that builds and signs the
reviewed release artifact. Commit and push the manifest on the mirrored default
branch. Do not publish an unsigned or partially reviewed release.

Then retry discovery with:
  $retry_command
EOF
}

git_clean() {
  local repo_dir="$1"
  local rebase_apply rebase_merge status

  rebase_apply="$(git -C "$repo_dir" rev-parse --path-format=absolute --git-path rebase-apply)" || return 1
  rebase_merge="$(git -C "$repo_dir" rev-parse --path-format=absolute --git-path rebase-merge)" || return 1
  status="$(git -C "$repo_dir" status --porcelain --untracked-files=normal)" || return 1

  [[ -z "$status" ]] &&
    [[ ! -d "$rebase_apply" ]] &&
    [[ ! -d "$rebase_merge" ]] &&
    ! git -C "$repo_dir" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 &&
    ! git -C "$repo_dir" rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null 2>&1 &&
    ! git -C "$repo_dir" rev-parse -q --verify REVERT_HEAD >/dev/null 2>&1
}

git_rebase_in_progress() {
  local repo_dir="$1"
  local rebase_apply rebase_merge

  rebase_apply="$(git -C "$repo_dir" rev-parse --path-format=absolute --git-path rebase-apply)"
  rebase_merge="$(git -C "$repo_dir" rev-parse --path-format=absolute --git-path rebase-merge)"
  [[ -d "$rebase_apply" || -d "$rebase_merge" ]]
}

build_manifest() {
  local repo_dir="$1"
  local tag="$2"
  local version="$3"
  local manifest_path="$repo_dir/automic-vault.yml"
  local build_script

  build_script="$(manifest_field "$manifest_path" build)"
  if [[ -z "$build_script" ]]; then
    echo "Missing build in $manifest_path" >&2
    return 1
  fi

  ensure_codesign_identity
  (
    cd "$repo_dir"
    COPYFILE_DISABLE=1 CI="${CI:-true}" TAG="$tag" VERSION="$version" bash -euo pipefail -c "$build_script"
  )
}

find_output() {
  local repo_dir="$1"
  local repo_name="$2"

  if [[ -f "$repo_dir/isotopes/$repo_name/out.tgz" ]]; then
    printf '%s\n' "$repo_dir/isotopes/$repo_name/out.tgz"
  elif [[ -f "$repo_dir/out.tgz" ]]; then
    printf '%s\n' "$repo_dir/out.tgz"
  else
    return 1
  fi
}

verify_archive_signatures() {
  local repo_name="$1"
  local archive_path="$2"
  local archive_dir file found=false

  archive_dir="$(mktemp -d "${TMPDIR:-/tmp}/automic-vault-isotope.XXXXXX")"
  if [[ "$repo_name" == gcloud ]]; then
    tar -tzf "$archive_path" | awk '
      $0 !~ /^Gcloud\.app\// || $0 ~ /(^|\/)\.\.?(\/|$)/ { exit 1 }
    ' || {
      echo "gcloud release archive must contain only safe Gcloud.app/ paths: $archive_path" >&2
      return 1
    }
    tar -xzf "$archive_path" --no-same-owner --no-same-permissions --no-acls --no-xattrs --no-fflags --safe-writes -C "$archive_dir"
    codesign --verify --deep --strict --all-architectures --verbose=2 "$archive_dir/Gcloud.app"
    rm -rf "$archive_dir"
    return 0
  fi
  if [[ "$repo_name" == wrangler ]]; then
    tar -tzf "$archive_path" | awk '
      $0 !~ /^Wrangler\.app\// || $0 ~ /(^|\/)\.\.?(\/|$)/ { exit 1 }
    ' || {
      echo "Wrangler release archive must contain only safe Wrangler.app/ paths: $archive_path" >&2
      return 1
    }
    tar -xzf "$archive_path" -C "$archive_dir"
    codesign --verify --deep --strict --verbose=2 "$archive_dir/Wrangler.app"
    rm -rf "$archive_dir"
    return 0
  fi
  tar -tzf "$archive_path" | awk '
    $0 !~ /^bin\// || $0 ~ /(^|\/)\.\.?(\/|$)/ { exit 1 }
  ' || {
    echo "Release archive must contain only safe bin/ paths: $archive_path" >&2
    return 1
  }
  tar -xzf "$archive_path" -C "$archive_dir"
  while IFS= read -r -d '' file; do
    found=true
    codesign --verify --strict --verbose=2 "$file"
  done < <(find "$archive_dir/bin" -type f -perm -111 -print0)
  if [[ "$found" == false ]]; then
    echo "Release archive contains no executable to verify: $archive_path" >&2
    rm -rf "$archive_dir"
    return 1
  fi
  rm -rf "$archive_dir"
}

formula_name() {
  case "$1" in
    aliyun-cli) echo aliyun-cli-isotope ;;
    opentofu) echo opentofu-isotope ;;
    oxide.rs) echo oxide-cli-isotope ;;
    fastly-cli) echo fastly-cli-isotope ;;
    go-sqlcmd) echo sqlcmd-isotope ;;
    goat) echo goat-isotope ;;
    railway-cli) echo railway-isotope ;;
    stripe-cli) echo stripe-isotope ;;
    doctl) echo doctl-isotope ;;
    scaleway-cli) echo scw-isotope ;;
    wrangler) echo wrangler-isotope ;;
    gcloud) echo gcloud-isotope ;;
    ordercli) echo ordercli-isotope ;;
    uaa-cli) echo uaa-cli-isotope ;;
    openhue-cli) echo openhue-cli-isotope ;;
    plumber) echo plumber-isotope ;;
    wakatime-cli) echo wakatime-cli-isotope ;;
    rclone) echo rclone-isotope ;;
    kubectl) echo kubectl-isotope ;;
    *) echo "$1" ;;
  esac
}

formula_files() {
  printf 'Formula/%s.rb\n' "$(formula_name "$1")"
  if [[ "$1" == stripe-cli ]]; then
    printf 'Formula/stripe-cli.rb\n'
  fi
}

update_formula() {
  local repo_name="$1"
  local tag="$2"
  local version="$3"
  local archive_path="$4"
  local formula_file formula_path sha256

  sha256="$(shasum -a 256 "$archive_path" | awk '{ print $1 }')"
  while IFS= read -r formula_file; do
    formula_path="$repo_root/$formula_file"
    [[ -f "$formula_path" ]] || continue
    ruby - "$formula_path" "$org/$repo_name" "$tag" "$version" "$sha256" <<'RUBY'
path, repo, tag, version, sha256 = ARGV
formula = File.read(path)
raise "missing release URL in #{path}" unless formula.sub!(/^  url ".*"$/, %(  url "https://github.com/#{repo}/releases/download/#{tag}/cli-#{version}.tgz"))
raise "missing SHA-256 in #{path}" unless formula.sub!(/^  sha256 ".*"$/, %(  sha256 "#{sha256}"))
File.write(path, formula)
RUBY
  done < <(formula_files "$repo_name")
}

verify_formula_install() {
  local repo_name="$1"
  local archive_path="$2"
  local formula_file formula_path

  while IFS= read -r formula_file; do
    formula_path="$repo_root/$formula_file"
    [[ -f "$formula_path" ]] || continue
    HOMEBREW_NO_AUTO_UPDATE=1 brew ruby "$script_dir/test-formula-install.rb" "$formula_path" "$archive_path" || return 1
  done < <(formula_files "$repo_name")
}

process_repo() {
  local repo_name="$1"
  local fork_repo="$org/$repo_name"
  local repo_dir="$clone_root/$repo_name"
  local repo_json upstream_repo upstream_default current_default release_json source_tag tag version release_url output archive_path status rebase_base post_tag_upstream formula_file pinned_version
  local source_archive=false
  local -a formula_files_to_commit=()

  echo "Checking $fork_repo"
  ensure_clone "$repo_name"

  repo_json="$(gh api "/repos/$fork_repo")"
  current_default="$(jq -r '.default_branch // empty' <<<"$repo_json")"
  if [[ "$repo_name" == gcloud ]]; then
    source_archive=true
    upstream_repo="Google Cloud CLI source archive"
    upstream_default="$current_default"
  else
    upstream_repo="$(jq -r '.parent.full_name // empty' <<<"$repo_json")"
    if [[ -z "$upstream_repo" ]]; then
      echo "Skipping $fork_repo: not a GitHub fork"
      return 0
    fi
    upstream_default="$(jq -r '.parent.default_branch // empty' <<<"$repo_json")"
  fi
  if [[ -z "$upstream_default" ]]; then
    echo "Skipping $fork_repo: upstream default branch is unavailable"
    return 0
  fi
  if [[ "$continue_update" == false ]]; then
    ensure_fork_branch "$repo_name" "$upstream_default" "$current_default"
  fi

  if [[ "$source_archive" == true && "$continue_update" == true ]]; then
    release_json="$(jq -cn --arg tag "$continue_tag" \
      --arg url "https://docs.cloud.google.com/sdk/docs/downloads-versioned-archives" \
      '{tag_name: $tag, html_url: $url}')"
  elif [[ "$source_archive" == true ]]; then
    release_json="$(gcloud_release_json)"
  elif [[ "$continue_update" == true ]]; then
    release_json="$(gh api -H "Accept: application/vnd.github+json" \
      "/repos/$upstream_repo/releases/tags/$continue_tag")"
  else
    release_json="$(latest_release_json "$upstream_repo" "$repo_name")"
  fi
  source_tag="$(jq -r '.tag_name' <<<"$release_json")"
  release_url="$(jq -r '.html_url' <<<"$release_json")"
  if [[ -z "$source_tag" || "$source_tag" == null ]]; then
    echo "Skipping $fork_repo: upstream has no latest release tag"
    return 0
  fi

  if [[ ! -f "$repo_dir/automic-vault.yml" ]]; then
    if [[ "$continue_update" == true ]]; then
      echo "Cannot continue $fork_repo: automic-vault.yml is unavailable" >&2
      return 1
    fi
    if [[ "$dry_run" == true && ! -e "$repo_dir" ]]; then
      echo "Would check automic-vault.yml after cloning $fork_repo"
    else
      handoff_missing_manifest "$repo_dir" "$fork_repo" "$upstream_repo" "$source_tag"
      exit 75
    fi
  fi

  tag="$source_tag"
  if [[ "$repo_name" == wrangler ]]; then
    version="$(sanitize_version "${source_tag#wrangler@}")"
    tag="v$version"
  else
    version="$(sanitize_version "$source_tag")"
  fi
  if release_exists "$fork_repo" "$tag"; then
    if release_is_complete "$fork_repo" "$tag" "cli-$version.tgz"; then
      echo "Skipping $fork_repo: release $tag already exists"
      return 0
    fi
    echo "Cannot continue $fork_repo: existing release $tag is incomplete" >&2
    return 1
  fi

  archive_path="$repo_dir/cli-$version.tgz"
  echo "New upstream release for $fork_repo: $upstream_repo $source_tag"

  if [[ "$dry_run" == true ]]; then
    if [[ "$continue_update" == true ]]; then
      echo "Would validate the repaired checkout, build, and release $archive_path"
    elif [[ "$source_archive" == true ]]; then
      echo "Would stop for the controlling agent to review the official source archive for $tag"
    else
      echo "Would rebase $upstream_default onto upstream tag $tag and stop for the controlling agent"
    fi
    return 0
  fi

  if [[ "$source_archive" == true && "$continue_update" == false ]]; then
    handoff_archive_to_agent "$repo_dir" "$fork_repo" "$source_tag"
    exit 75
  elif [[ "$source_archive" == false ]]; then
    set_upstream_remote "$repo_dir" "$upstream_repo"
    if [[ "$(git -C "$repo_dir" rev-parse --is-shallow-repository)" == true ]]; then
      git -C "$repo_dir" fetch --no-tags --depth=1 upstream "+refs/tags/$source_tag:refs/tags/$source_tag"
      git -C "$repo_dir" fetch --no-tags --depth=1 upstream "+refs/heads/$upstream_default:refs/remotes/upstream/$upstream_default"
    else
      git -C "$repo_dir" fetch --no-tags upstream "+refs/tags/$source_tag:refs/tags/$source_tag"
      git -C "$repo_dir" fetch --no-tags upstream "+refs/heads/$upstream_default:refs/remotes/upstream/$upstream_default"
    fi
  fi

  if [[ "$source_archive" == false && "$continue_update" == false ]]; then
    rebase_base="refs/tags/$source_tag"
    if git -C "$repo_dir" merge-base --is-ancestor "refs/remotes/upstream/$upstream_default" HEAD; then
      rebase_base="refs/remotes/upstream/$upstream_default"
    fi
    set +e
    git -C "$repo_dir" rebase --onto "refs/tags/$source_tag" "$rebase_base"
    status=$?
    set -e
    handoff_to_agent "$repo_dir" "$fork_repo" "$upstream_repo" "$source_tag" "$status"
    exit 75
  fi

  if [[ "$(git -C "$repo_dir" branch --show-current)" != "$upstream_default" ]]; then
    echo "Cannot continue $fork_repo: checkout must be on $upstream_default" >&2
    return 1
  fi
  if ! git_clean "$repo_dir"; then
    echo "Cannot continue $fork_repo: checkout is not clean" >&2
    git -C "$repo_dir" status --short >&2
    return 1
  fi
  if [[ "$source_archive" == true ]]; then
    pinned_version="$(jq -er '.gcloud.version' "$repo_dir/upstream.json")"
    if [[ "$pinned_version" != "$version" ]]; then
      echo "Cannot continue $fork_repo: upstream.json pins $pinned_version, expected $version" >&2
      return 1
    fi
  elif ! git -C "$repo_dir" merge-base --is-ancestor "refs/tags/$source_tag" HEAD; then
    echo "Cannot continue $fork_repo: HEAD is not based on upstream tag $source_tag" >&2
    return 1
  fi
  if [[ "$source_archive" == false ]]; then
    post_tag_upstream="$({
      while read -r commit; do
        if git -C "$repo_dir" merge-base --is-ancestor "$commit" "refs/remotes/upstream/$upstream_default"; then
          printf '%s\n' "$commit"
        fi
      done < <(git -C "$repo_dir" rev-list "refs/tags/$source_tag..HEAD")
    })"
    if [[ -n "$post_tag_upstream" ]]; then
      echo "Cannot continue $fork_repo: HEAD includes upstream commits newer than $tag" >&2
      printf '%s\n' "$post_tag_upstream" >&2
      return 1
    fi
  fi

  git -C "$repo_dir" tag -f "$tag" HEAD
  build_manifest "$repo_dir" "$source_tag" "$version"
  output="$(find_output "$repo_dir" "$repo_name")"
  mv -f "$output" "$archive_path"
  verify_archive_signatures "$repo_name" "$archive_path"
  update_formula "$repo_name" "$tag" "$version" "$archive_path"
  verify_formula_install "$repo_name" "$archive_path"

  if [[ "$source_archive" == true ]]; then
    git -C "$repo_dir" push origin "HEAD:$upstream_default"
  else
    git -C "$repo_dir" push origin "HEAD:$upstream_default" --force-with-lease
  fi
  git -C "$repo_dir" push origin "+refs/tags/$tag:refs/tags/$tag"
  gh release create "$tag" "$archive_path" \
    --repo "$fork_repo" \
    --title "$tag" \
    --verify-tag \
    --notes "Built from $upstream_repo $source_tag: $release_url"
  if ! release_is_complete "$fork_repo" "$tag" "cli-$version.tgz"; then
    echo "Release creation did not produce a complete $fork_repo $tag release" >&2
    return 1
  fi
  while IFS= read -r formula_file; do
    if ! git -C "$repo_root" ls-files --error-unmatch "$formula_file" >/dev/null 2>&1 ||
      ! git -C "$repo_root" diff --quiet -- "$formula_file"; then
      formula_files_to_commit+=("$formula_file")
    fi
  done < <(formula_files "$repo_name")
  if (( ${#formula_files_to_commit[@]} > 0 )); then
    git -C "$repo_root" add "${formula_files_to_commit[@]}"
    git -C "$repo_root" commit -m "Update $repo_name isotope to $version"
    git -C "$repo_root" push origin HEAD
  fi
  git -C "$repo_dir" clean -fd
}

repo_names="$(
  gh repo list "$org" --limit 1000 --json isFork,name \
    --jq '.[] | select(.isFork or .name == "gcloud") | .name'
)"
if [[ -n "$only_repo" ]]; then
  repo_names="$(awk -v repo="$only_repo" '$0 == repo' <<<"$repo_names")"
fi
if [[ -z "$repo_names" ]]; then
  echo "No repositories found for $org" >&2
  exit 1
fi

while IFS= read -r repo_name; do
  [[ -n "$repo_name" ]] || continue
  process_repo "$repo_name"
done <<<"$repo_names"
