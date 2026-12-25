#!/usr/bin/env bash
# Channel sync for metacraft-labs/nixpkgs. Driven by
# .github/workflows/sync-channels.yml; every step of that workflow is one
# subcommand here, so a run can be reproduced locally step by step.
#
#   sync.sh plan                 find the carried series, emit the channel matrix
#   sync.sh rebase  <channel>    rebase the series onto upstream <channel>
#   sync.sh checkout             materialise the rebased tree from the bundle
#   sync.sh build   <system>     build every carried package available on <system>
#   sync.sh publish <channel>    push the rebased tree to <channel>-metacraft
#   sync.sh verify  <channel> <system>
#                                install from the published branch and smoke-test
#
# and, driven by .github/workflows/follow-releases.yml:
#   sync.sh follow <package>     commit <package>'s newest published release on
#                                top of the series (then: sync.sh build)
#   sync.sh push-series          push that commit to the series branch
#
# The carried series is the commits of the `metacraft` branch that are not in
# upstream NixOS/nixpkgs (see README.md). It may only touch pkgs/by-name/.
#
# <channel> is always the UPSTREAM channel name (`nixos-26.05`). The fork
# branch that carries it is that name plus channels.json's "branchSuffix"
# (`nixos-26.05-metacraft`). While channels.json's "legacyBranches.publish" is
# true, every revision is also published under the old unsuffixed name, in the
# same atomic push (README.md, "Branch names").
set -euo pipefail

FORK="${FORK:-metacraft-labs/nixpkgs}"
UPSTREAM="${UPSTREAM:-NixOS/nixpkgs}"
CONFIG="${CONFIG:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/channels.json}"
WORK="${WORK:-${RUNNER_TEMP:-/tmp}/nixpkgs}"
BUNDLE="${BUNDLE:-${RUNNER_TEMP:-/tmp}/series.bundle}"
SERIES_BRANCH=$(jq -r .series "$CONFIG")
BRANCH_SUFFIX=$(jq -r '.branchSuffix // ""' "$CONFIG")
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

out() { # key=value to the step outputs (or stdout outside Actions)
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then echo "$1" >>"$GITHUB_OUTPUT"; fi
  echo "output: $1" >&2
}
summary() { if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then cat >>"$GITHUB_STEP_SUMMARY"; else cat >&2; fi; }
die() { echo "::error::$*" >&2; exit 1; }

git_in() { git -C "$WORK" "$@"; }

# The fork branch that carries upstream <channel>.
branch_of() { echo "$1$BRANCH_SUFFIX"; }
# Whether the old unsuffixed names are still published (the transition window).
legacy_publish() {
  [[ -n "$BRANCH_SUFFIX" && "$(jq -r '.legacyBranches.publish // false' "$CONFIG")" == true ]]
}
remote_sha() { git ls-remote "https://github.com/$FORK.git" "$1" | cut -f1; }

init_work() {
  rm -rf "$WORK"
  git init -q "$WORK"
  git_in config user.name "metacraft-labs channel sync"
  git_in config user.email "channel-sync@metacraft-labs.com"
  git_in config advice.detachedHead false
  git_in remote add origin "https://github.com/$FORK.git"
  git_in remote add upstream "https://github.com/$UPSTREAM.git"
}

# ---------------------------------------------------------------------------
cmd_plan() {
  local compare base len head files bad
  # The series is exactly what `metacraft` has that upstream master does not.
  # Channel heads are all commits of upstream master or of a release branch
  # forked from it, so this merge base is where the series starts.
  compare=$(gh api "repos/$UPSTREAM/compare/master...${FORK%%/*}:${FORK##*/}:$SERIES_BRANCH")
  base=$(jq -r .merge_base_commit.sha <<<"$compare")
  len=$(jq -r .ahead_by <<<"$compare")
  head=$(gh api "repos/$FORK/branches/$SERIES_BRANCH" --jq .commit.sha)
  [[ "$len" -gt 0 ]] || die "$SERIES_BRANCH carries no commits over upstream"
  [[ "$len" -le 250 ]] || die "$SERIES_BRANCH is $len commits ahead; the compare API lists at most 250"

  files=$(jq -r '.files[].filename' <<<"$compare")
  bad=$(grep -v '^pkgs/by-name/' <<<"$files" || true)
  if [[ -n "$bad" ]]; then
    die "$SERIES_BRANCH touches files outside pkgs/by-name/: $(tr '\n' ' ' <<<"$bad")"
  fi

  out "series_base=$base"
  out "series_len=$len"
  out "series_head=$head"

  local filter="${CHANNELS:-}" matrix
  matrix=$(jq -c --arg f "$filter" '
      [.channels[]
        | select(.status == "active")
        | select($f == "" or (.name | IN($f | split(",") | map(gsub("^ +| +$"; ""))[])))
        | .name]' "$CONFIG")
  [[ "$matrix" != "[]" ]] || die "no active channel matches '${filter}'"
  out "channels=$matrix"

  # A NixOS release upstream that we do not track yet is somebody's job to add.
  local known upstream_releases missing=()
  known=$(jq -r '.channels[].name' "$CONFIG")
  upstream_releases=$(git ls-remote --heads "https://github.com/$UPSTREAM.git" 'nixos-[0-9]*' |
    sed -n 's|.*refs/heads/\(nixos-[0-9][0-9]\.[0-9][0-9]\)$|\1|p' | sort -V | tail -1)
  for r in $upstream_releases; do
    grep -qx "$r" <<<"$known" || missing+=("$r")
  done
  out "untracked_release=${missing[*]:-}"

  # The transition window has an end date; past it, somebody must freeze the
  # unsuffixed branches (README.md, "Branch names").
  local legacy_until="" overdue=""
  if legacy_publish; then
    legacy_until=$(jq -r '.legacyBranches.until // ""' "$CONFIG")
    if [[ -n "$legacy_until" && "$(date -u +%F)" > "$legacy_until" ]]; then overdue=$legacy_until; fi
  fi
  out "legacy_overdue=$overdue"

  {
    echo "### Carried series"
    echo
    echo "\`$SERIES_BRANCH\` @ \`${head:0:12}\`: $len commit(s) on upstream \`${base:0:12}\`"
    echo
    echo '```'
    echo "$files"
    echo '```'
    echo
    echo "Channels: \`$matrix\`, published as \`<channel>$BRANCH_SUFFIX\`"
    if legacy_publish; then
      echo
      echo "Also published under the unsuffixed names until ${legacy_until:-<no end date>}."
    fi
    if [[ -n "$overdue" ]]; then
      echo
      echo "**The unsuffixed names are past their end date ($overdue): freeze them.**"
    fi
    if [[ ${#missing[@]} -gt 0 ]]; then
      echo
      echo "**Upstream has ${missing[*]}, which channels.json does not list.**"
    fi
  } | summary
}

# ---------------------------------------------------------------------------
cmd_rebase() {
  local channel=$1
  : "${SERIES_BASE:?}" "${SERIES_LEN:?}" "${SERIES_HEAD:?}"
  init_work
  git_in fetch -q --no-tags --depth=1 upstream "+refs/heads/$channel:refs/remotes/upstream/$channel"
  git_in fetch -q --no-tags --depth=$((SERIES_LEN + 1)) origin "$SERIES_HEAD"
  local upstream_sha
  upstream_sha=$(git_in rev-parse "refs/remotes/upstream/$channel")

  [[ "$(git_in rev-parse "$SERIES_HEAD~$SERIES_LEN")" == "$SERIES_BASE" ]] ||
    die "$SERIES_BRANCH~$SERIES_LEN is not the merge base $SERIES_BASE; did $SERIES_BRANCH move?"

  git_in checkout -q -B result "$SERIES_HEAD"
  if ! git_in rebase -q --onto "$upstream_sha" "$SERIES_BASE" result 2>"$WORK.rebase.log"; then
    local conflicted
    conflicted=$(git_in diff --name-only --diff-filter=U || true)
    {
      echo "### Rebase of \`$SERIES_BRANCH\` onto upstream \`$channel\` conflicts"
      echo
      echo "Upstream \`$channel\` @ \`$upstream_sha\`."
      echo
      echo "Conflicting files:"
      echo '```'
      echo "${conflicted:-<none listed>}"
      echo '```'
      echo '```'
      tail -n 40 "$WORK.rebase.log"
      echo '```'
      echo
      echo "If upstream now carries one of these packages, it has been accepted"
      echo "upstream: drop its commits from \`$SERIES_BRANCH\` (README, \"Upstreaming\")."
    } | tee "${RUNNER_TEMP:-/tmp}/failure.md" | summary
    git_in rebase --abort || true
    out "stage=conflict"
    die "rebase onto upstream $channel conflicts: ${conflicted:-see log}"
  fi
  local result_sha
  result_sha=$(git_in rev-parse result)

  # What the fork branches hold now, and whether this run would change them.
  # A branch is current when it is this upstream head plus a series with the
  # same tree as the rebase just made.
  is_current() {
    [[ -n "$1" ]] &&
      git_in fetch -q --no-tags --depth=$((SERIES_LEN + 1)) origin "$1" 2>/dev/null &&
      [[ "$(git_in rev-parse "$1~$SERIES_LEN" 2>/dev/null)" == "$upstream_sha" ]] &&
      [[ "$(git_in rev-parse "$1^{tree}")" == "$(git_in rev-parse "result^{tree}")" ]]
  }
  local branch old_sha legacy_old_sha="" changed=true
  branch=$(branch_of "$channel")
  old_sha=$(remote_sha "refs/heads/$branch")
  if legacy_publish; then legacy_old_sha=$(remote_sha "refs/heads/$channel"); fi
  if is_current "$old_sha" && { ! legacy_publish || is_current "$legacy_old_sha"; }; then
    changed=false
  fi

  git_in bundle create -q "$BUNDLE" refs/heads/result "^$upstream_sha"
  out "upstream_sha=$upstream_sha"
  out "result_sha=$result_sha"
  out "old_sha=$old_sha"
  out "legacy_old_sha=$legacy_old_sha"
  out "changed=$changed"
  {
    echo "### \`$branch\` (upstream \`$channel\`)"
    echo
    echo "- upstream: \`$upstream_sha\`"
    echo "- rebased:  \`$result_sha\`"
    echo "- current:  \`${old_sha:-<branch does not exist>}\`"
    if legacy_publish; then
      echo "- current \`$channel\` (unsuffixed): \`${legacy_old_sha:-<branch does not exist>}\`"
    fi
    echo "- changed:  $changed"
  } | summary
}

# ---------------------------------------------------------------------------
cmd_checkout() {
  : "${UPSTREAM_SHA:?}" "${RESULT_SHA:?}"
  init_work
  git_in fetch -q --no-tags --depth=1 upstream "$UPSTREAM_SHA"
  git_in bundle verify -q "$BUNDLE"
  git_in fetch -q "$BUNDLE" "refs/heads/result:refs/heads/result"
  [[ "$(git_in rev-parse result)" == "$RESULT_SHA" ]] || die "bundle does not hold $RESULT_SHA"
  git_in checkout -q result
}

carried_packages() { # attribute names of the pkgs/by-name directories the series touches
  git_in diff --name-only "$UPSTREAM_SHA" result -- pkgs/by-name |
    sed -n 's|^pkgs/by-name/[^/]*/\([^/]*\)/.*|\1|p' | sort -u
}

# ---------------------------------------------------------------------------
cmd_build() {
  local system=$1 attr available failed=() built=()
  : "${UPSTREAM_SHA:?}"
  export NIXPKGS_ALLOW_UNFREE=1
  cd "$WORK"
  for attr in $(carried_packages); do
    available=$(nix eval --impure --raw --expr "
      let pkgs = import ./. { system = \"$system\"; };
          p = pkgs.$attr;
      in if pkgs.lib.meta.availableOn pkgs.stdenv.hostPlatform p && !(p.meta.broken or false)
         then \"yes\" else \"no\"")
    if [[ "$available" != yes ]]; then
      echo "::notice::$attr is not available on $system; skipped"
      continue
    fi
    echo "::group::nix build $attr ($system)"
    if nix build --impure -L --file . "$attr" --out-link "result-$attr"; then
      echo "::endgroup::"
      echo "::group::smoke test $attr ($system)"
      if VERSION=$(nix eval --impure --raw --file . "$attr.version") WORK="$WORK" \
        bash "$SCRIPTS/smoke.sh" "$attr" "$(readlink "result-$attr")" "$system"; then
        built+=("$attr=$(readlink "result-$attr")")
      else
        failed+=("$attr (smoke test)")
      fi
    else
      failed+=("$attr")
    fi
    echo "::endgroup::"
  done
  {
    echo "### Build on \`$system\`"
    for b in ${built[@]+"${built[@]}"}; do echo "- ok: \`${b%%=*}\` → \`${b#*=}\`"; done
    for f in ${failed[@]+"${failed[@]}"}; do echo "- **failed: \`$f\`**"; done
  } | summary
  if [[ ${#failed[@]} -gt 0 ]]; then
    printf 'Build failed on %s: %s\n' "$system" "${failed[*]}" >"${RUNNER_TEMP:-/tmp}/failure.md"
    die "build failed on $system: ${failed[*]}"
  fi
  # Skipping an unavailable package is right for a channel sync, but a run that
  # exists to build one package must not pass without having built it.
  if [[ -n "${REQUIRE_BUILT:-}" && " ${built[*]-} " != *" $REQUIRE_BUILT="* ]]; then
    die "$REQUIRE_BUILT was not built on $system (marked broken, or not available there)"
  fi
}

# ---------------------------------------------------------------------------
# After publishing: install from the published branch exactly as a user
# does (`nix build github:…/<channel>#pkg`, `nix profile install`) and
# smoke-test the result. The branch is already published; a failure here
# opens the channel's issue.
cmd_verify() {
  local channel=$1 system=$2 attr available ref rev profile branch failed=()
  : "${RESULT_SHA:?}" "${UPSTREAM_SHA:?}"
  export NIXPKGS_ALLOW_UNFREE=1
  branch=$(branch_of "$channel")
  ref="github:$FORK/$branch"
  rev=$(nix flake metadata --json --refresh "$ref" | jq -r .locked.rev)
  if [[ "$rev" != "$RESULT_SHA" ]]; then
    echo "::notice::$branch moved on to $rev since this run published $RESULT_SHA; not verifying"
    return 0
  fi
  # The unsuffixed name carries the same revision, so installing from it would
  # repeat the install below; check that it resolves to that revision.
  if legacy_publish; then
    local legacy_rev
    legacy_rev=$(nix flake metadata --json --refresh "github:$FORK/$channel" | jq -r .locked.rev)
    if [[ "$legacy_rev" == "$RESULT_SHA" ]]; then
      echo "- verified: \`github:$FORK/$channel\` resolves to \`$RESULT_SHA\`" | summary
    else
      echo "::notice::$channel moved on to $legacy_rev since this run published $RESULT_SHA"
    fi
  fi
  cd "$WORK"
  for attr in $(carried_packages); do
    available=$(nix eval --impure --raw --expr "
      let pkgs = import ./. { system = \"$system\"; };
          p = pkgs.$attr;
      in if pkgs.lib.meta.availableOn pkgs.stdenv.hostPlatform p && !(p.meta.broken or false)
         then \"yes\" else \"no\"")
    [[ "$available" == yes ]] || continue
    profile="${RUNNER_TEMP:-/tmp}/profile-$attr"
    echo "::group::$ref#$attr ($system)"
    if nix build --impure -L --no-link "$ref#$attr" &&
      nix profile install --impure --profile "$profile" "$ref#$attr" &&
      VERSION=$(nix eval --impure --raw "$ref#$attr.version") WORK="$WORK" \
        bash "$SCRIPTS/smoke.sh" "$attr" "$profile" "$system"; then
      echo "- verified: \`nix profile install $ref#$attr\` on $system" | summary
    else
      failed+=("$attr")
    fi
    echo "::endgroup::"
  done
  if [[ ${#failed[@]} -gt 0 ]]; then
    printf 'Installing from the published %s failed on %s: %s\n' \
      "$branch" "$system" "${failed[*]}" >"${RUNNER_TEMP:-/tmp}/failure.md"
    die "verification of published $branch failed on $system: ${failed[*]}"
  fi
}

# ---------------------------------------------------------------------------
cmd_publish() {
  local channel=$1
  : "${RESULT_SHA:?}" "${SERIES_HEAD:?}"
  local tracks branch names=() args=() n ref stamp got
  tracks=$(jq -r .seriesTracks "$CONFIG")
  branch=$(branch_of "$channel")
  git_in remote set-url --push origin "git@github.com:$FORK.git"
  # --force-with-lease against the tip this run started from: if anything else
  # moved a branch in the meantime, do not overwrite it. The push is atomic, so
  # the two names never disagree.
  # Channel branches are rewritten, but a user's flake.lock names a revision:
  # keep every published revision reachable under refs/archive/<branch>/,
  # which is not a branch or tag and so stays out of listings.
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  names=("$branch")
  args=(--force-with-lease="refs/heads/$branch:${OLD_SHA:-}")
  if legacy_publish; then
    names+=("$channel")
    args+=(--force-with-lease="refs/heads/$channel:${LEGACY_OLD_SHA:-}")
  fi
  for n in "${names[@]}"; do
    args+=("$RESULT_SHA:refs/heads/$n" "$RESULT_SHA:refs/archive/$n/$stamp")
  done
  git_in push --atomic origin "${args[@]}"

  # Read the published refs back from GitHub.
  for n in "${names[@]}"; do
    for ref in "refs/heads/$n" "refs/archive/$n/$stamp"; do
      got=$(remote_sha "$ref")
      [[ "$got" == "$RESULT_SHA" ]] || die "$ref is ${got:-missing} after the push, not $RESULT_SHA"
    done
    echo "published $n = $RESULT_SHA (archived as refs/archive/$n/$stamp)" | summary
  done

  # The series branch itself follows the channel it tracks, so it never falls
  # far behind upstream. A human push since the run started wins.
  if [[ "$channel" == "$tracks" ]]; then
    if git_in push --force-with-lease="refs/heads/$SERIES_BRANCH:$SERIES_HEAD" origin \
      "$RESULT_SHA:refs/heads/$SERIES_BRANCH"; then
      echo "moved $SERIES_BRANCH onto upstream $channel" | summary
    else
      echo "::warning::$SERIES_BRANCH moved during the run; left as is"
    fi
  fi
}

# ---------------------------------------------------------------------------
package_dir() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9_-]+$ ]] || die "not a package name: '$1'"
  echo "pkgs/by-name/${1:0:2}/$1"
}

# Refuses a `result` whose commit touches anything but the package's directory.
# --no-renames, so that moving a file into the directory shows its old path too.
only_package_changed() {
  local dir=$1 outside index
  outside=$(git_in diff-tree -r --no-renames --name-only result^ result -- . ":(exclude,literal)$dir") ||
    die "cannot compare result with its parent"
  [[ -z "$outside" ]] || die "the update changed files outside $dir: $outside"
  # A list of files cannot show an empty directory or a malformed entry. So also
  # rebuild the tree, the parent's with only this directory replaced, and compare.
  index=$(git_in rev-parse --absolute-git-dir)/only-package-index
  rm -f "$index"
  GIT_INDEX_FILE=$index git_in read-tree result^
  GIT_INDEX_FILE=$index git_in rm -rfq --cached --ignore-unmatch -- "$dir"
  GIT_INDEX_FILE=$index git_in read-tree --prefix="$dir/" "result:$dir" || die "result has no $dir"
  [[ "$(GIT_INDEX_FILE=$index git_in write-tree)" == "$(git_in rev-parse 'result^{tree}')" ]] ||
    die "the update changed the tree outside $dir"
}

# Put the newest published release of one package on top of the series, using
# the package's own update.sh. Leaves the tree in $WORK and the commit in
# $BUNDLE. With UPSTREAM_SHA=<series_head> and REQUIRE_BUILT=<package>,
# `sync.sh build` then builds and smoke-tests exactly the package that moved.
# The update.sh of a followed package takes a version, and prints the newest
# published one for `--print-latest`.
cmd_follow() {
  local attr=$1 dir head old new got result_sha
  dir=$(package_dir "$attr")
  head=$(remote_sha "refs/heads/$SERIES_BRANCH")
  [[ -n "$head" ]] || die "cannot read $SERIES_BRANCH of $FORK"
  init_work
  git_in fetch -q --no-tags --depth=1 origin "$head"
  git_in checkout -q -B result "$head"
  [[ -x "$WORK/$dir/update.sh" ]] || die "$attr has no $dir/update.sh to follow releases with"

  package_version() { nix eval --impure --raw --file "$WORK" "$attr.version"; }
  # Its nix-shell shebang needs <nixpkgs>, which a fresh runner does not have:
  # use the tree being updated.
  update() { NIX_PATH="nixpkgs=$WORK" "$WORK/$dir/update.sh" "$@"; }
  old=$(package_version)
  new=$(update --print-latest)
  [[ "$new" =~ ^[0-9]+(\.[0-9]+)+$ ]] || die "$attr's newest release is not a version: '$new'"
  out "series_head=$head"
  if [[ "$new" == "$old" ]]; then
    echo "$attr is at its newest published release, $old" | summary
    out "changed=false"
    return 0
  fi
  # "Latest" on GitHub can be an older line's patch release. Never go back.
  if [[ "$(printf '%s\n' "$old" "$new" | sort -V | tail -n1)" != "$new" ]]; then
    echo "::notice::$attr: the latest release $new is older than the packaged $old; left as is"
    out "changed=false"
    return 0
  fi
  update "$new"
  got=$(package_version)
  [[ "$got" == "$new" ]] || die "$attr's update.sh $new left the package at $got"
  git_in add -A
  git_in commit -q -m "$attr: $old -> $new"
  only_package_changed "$dir"
  result_sha=$(git_in rev-parse result)
  git_in bundle create -q "$BUNDLE" refs/heads/result "^$head"
  out "result_sha=$result_sha"
  out "changed=true"
  echo "$attr: $old -> $new, \`$result_sha\` on \`$head\`" | summary
}

# A plain fast-forward push: if the series branch moved since `follow` read it,
# the push is refused and the next run starts from the new tip. The commit comes
# from the job that ran the package's code, so it is checked again here, where
# the push key is; PACKAGE must come from the workflow's input, not that job.
cmd_push_series() {
  : "${PACKAGE:?}" "${SERIES_HEAD:?}" "${RESULT_SHA:?}"
  local dir
  dir=$(package_dir "$PACKAGE")
  # Git takes options where it takes a commit.
  [[ "$SERIES_HEAD" =~ ^[0-9a-f]{40}$ && "$RESULT_SHA" =~ ^[0-9a-f]{40}$ ]] || die "not commit ids: '$SERIES_HEAD' '$RESULT_SHA'"
  # Git also fetches from a directory, with the settings it finds there.
  [[ -f "$BUNDLE" && ! -L "$BUNDLE" ]] || die "$BUNDLE is not a file"
  init_work
  git_in fetch -q --no-tags --depth=1 origin "$SERIES_HEAD"
  git_in -c fetch.fsckObjects=true fetch -q "$BUNDLE" "refs/heads/result:refs/heads/result"
  [[ "$(git_in rev-parse result)" == "$RESULT_SHA" ]] || die "bundle does not hold $RESULT_SHA"
  [[ "$(git_in rev-parse result^@)" == "$SERIES_HEAD" ]] || die "$RESULT_SHA is not one commit on $SERIES_HEAD"
  only_package_changed "$dir"
  if [[ "$(remote_sha "refs/heads/$SERIES_BRANCH")" != "$SERIES_HEAD" ]]; then
    echo "::warning::$SERIES_BRANCH moved during the run; the next run retries"
    out "pushed=false"
    return 0
  fi
  git_in remote set-url --push origin "${PUSH_URL:-git@github.com:$FORK.git}"
  git_in push origin "$RESULT_SHA:refs/heads/$SERIES_BRANCH"
  out "pushed=true"
  echo "moved $SERIES_BRANCH to \`$RESULT_SHA\`" | summary
}

case "${1:-}" in
  plan) cmd_plan ;;
  rebase) cmd_rebase "$2" ;;
  checkout) cmd_checkout ;;
  build) cmd_build "$2" ;;
  publish) cmd_publish "$2" ;;
  verify) cmd_verify "$2" "$3" ;;
  follow) cmd_follow "$2" ;;
  push-series) cmd_push_series ;;
  *) die "usage: $0 plan|rebase <channel>|checkout|build <system>|publish <channel>|verify <channel> <system>|follow <package>|push-series" ;;
esac
