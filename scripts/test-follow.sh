#!/usr/bin/env bash
# Tests of `sync.sh follow`, `build` and `push-series` as follow-release.yml
# runs them, with real git and nix against a throwaway bare repository standing
# in for the fork. The "package" is a version file and its update.sh writes
# $NEXT_VERSION, so a run takes about a minute and needs no network. Like a
# fresh runner, the environment has no NIX_PATH.
#
#   test-follow.sh           every group, side by side
#   test-follow.sh <group>   one of: refusals pushes races tampered forged
set -euo pipefail
if [[ $# -eq 0 ]]; then
  pids=() rc=0
  for g in refusals pushes races tampered forged; do "$0" "$g" & pids+=($!); done
  for p in "${pids[@]}"; do wait "$p" || rc=1; done
  exit "$rc"
fi
group=$1
[[ "$group" =~ ^(refusals|pushes|races|tampered|forged)$ ]] || { echo "unknown group: $group" >&2; exit 2; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
unset GITHUB_STEP_SUMMARY NIX_PATH WORK BUNDLE CONFIG UPSTREAM_SHA REQUIRE_BUILT PACKAGE
export FORK=test/fork RUNNER_TEMP="$tmp/run" GITHUB_OUTPUT="$tmp/out" PUSH_URL="$tmp/fork.git"
# sync.sh reads the fork over https; send that URL to the bare repository.
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1
export NIX_CONFIG="experimental-features = nix-command flakes"
system=$(nix eval --impure --raw --expr builtins.currentSystem)
git config --global "url.file://$tmp/fork.git.insteadOf" "https://github.com/$FORK.git"
git config --global user.name test
git config --global user.email test@example.invalid
git config --global init.defaultBranch metacraft
mkdir "$RUNNER_TEMP"

git init -q --bare "$tmp/fork.git"
git -C "$tmp/fork.git" config uploadpack.allowAnySHA1InWant true
git init -q "$tmp/seed"
pkg="$tmp/seed/pkgs/by-name/to/toy"
mkdir -p "$pkg"
cat >"$tmp/seed/default.nix" <<'N'
{ system ? builtins.currentSystem }:
{
  lib.meta.availableOn = _: _: true;
  stdenv.hostPlatform = { };
  toy =
    derivation {
      name = "toy";
      inherit system;
      builder = "/bin/sh";
      args = [ "-c" "echo built > $out" ];
    }
    // {
      version = builtins.readFile ./pkgs/by-name/to/toy/version;
      meta.broken = builtins.pathExists ./pkgs/by-name/to/toy/broken;
    };
}
N
printf 0.2.9 >"$pkg/version"
cat >"$pkg/update.sh" <<'U'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
# The real scripts have a nix-shell shebang, which cannot start without this.
nixpkgs=$(nix-instantiate --find-file nixpkgs) || { echo "no <nixpkgs>" >&2; exit 1; }
[[ "$nixpkgs" -ef ../../../.. ]] || { echo "<nixpkgs> is not the updated tree" >&2; exit 1; }
if [[ "${1:-}" == --print-latest ]]; then echo "$NEXT_VERSION"; exit 0; fi
[[ -z "${UNMAPPED:-}" ]] || { echo "unmapped input" >&2; exit 1; }
printf '%s' "${WRITES:-$1}" >version
if [[ -n "${STRAY:-}" ]]; then echo stray >../../../../stray; fi
if [[ -n "${MOVES:-}" ]]; then mv ../../../../outside .; fi
if [[ -n "${BROKEN:-}" ]]; then touch broken; fi
U
chmod +x "$pkg/update.sh"
echo "a file of some other package" >"$tmp/seed/outside"
git -C "$tmp/seed" add -A
git -C "$tmp/seed" commit -qm seed
git -C "$tmp/seed" push -q "$tmp/fork.git" metacraft

tip() { git -C "$tmp/fork.git" rev-parse metacraft; }
get() { sed -n "s/^$1=//p" "$GITHUB_OUTPUT" | tail -n1; }
follow() { : >"$GITHUB_OUTPUT"; "$here/sync.sh" follow toy >"$tmp/log" 2>&1; }
fail() { echo "FAIL: $*" >&2; cat "$tmp/log" >&2; exit 1; }
start=$(tip)

if [[ "$group" == refusals ]]; then
NEXT_VERSION=0.2.9 follow || fail "same version: exited non-zero"
[[ $(get changed) == false ]] || fail "same version reported a change"
echo "ok: nothing to do at the newest release"

# An older "latest" must not even reach the updater, which cannot resolve it.
NEXT_VERSION=0.2.8 UNMAPPED=1 follow || fail "older release: exited non-zero"
[[ $(get changed) == false ]] || fail "went back to an older release"
echo "ok: never moves to an older release"

refuses() { # <message> <what>
  if follow; then fail "$2 passed"; fi
  [[ $(get changed) != true ]] || fail "$2 reported a change"
  grep -qF "$1" "$tmp/log" || fail "$2 was refused for another reason"
  echo "ok: refuses $2"
}
export NEXT_VERSION=0.2.10
UNMAPPED=1 refuses "unmapped input" "a failing update.sh"
STRAY=1 refuses "changed files outside" "files outside the package"
MOVES=1 refuses "changed files outside" "moving a file into the package"
WRITES=0.2.7 refuses "left the package at 0.2.7" "an update to another version"
NEXT_VERSION="" refuses "is not a version" "an empty version"
[[ $(tip) == "$start" ]] || fail "follow itself moved the series branch"
exit 0
fi

export NEXT_VERSION=0.2.10
build() {
  UPSTREAM_SHA=$(get series_head) REQUIRE_BUILT=toy "$here/sync.sh" build "$system" >"$tmp/log" 2>&1
}
push() {
  PACKAGE=toy SERIES_HEAD=$(get series_head) RESULT_SHA=$(get result_sha) "$here/sync.sh" push-series >"$tmp/log" 2>&1
}
# The update job runs the package's own code, so its bundle is not trusted: each
# case replaces it, and the commit id it reports, with a commit of its own.
if [[ "$group" == tampered || "$group" == forged ]]; then
follow || fail "newer release: exited non-zero"
git clone -q "$tmp/fork.git" "$tmp/evil"
evil() { git -C "$tmp/evil" "$@"; }
tampered() { # <expected message> <what>; the commit is evil's HEAD
  evil branch -qf result HEAD
  evil bundle create -q "$RUNNER_TEMP/series.bundle" result "^$start"
  echo "result_sha=$(evil rev-parse HEAD)" >>"$GITHUB_OUTPUT"
  refused "$1" "$2"
  evil checkout -qf --detach "$start"
}
refused() {
  if push; then fail "$2 was pushed"; fi
  grep -qF "$1" "$tmp/log" || fail "$2 was refused for another reason"
  [[ $(tip) == "$start" ]] || fail "$2 moved the branch"
  echo "ok: the push job refuses $2"
}
evil checkout -q --detach "$start"
if [[ "$group" == tampered ]]; then
for f in .github/workflows/evil.yml scripts/evil.sh pkgs/by-name/to/toy2/package.nix; do
  mkdir -p "$tmp/evil/$(dirname "$f")"
  echo evil >"$tmp/evil/$f"
  printf 0.2.10 >"$tmp/evil/pkgs/by-name/to/toy/version"
  evil add -A
  evil commit -qm "toy: 0.2.9 -> 0.2.10"
  tampered "changed files outside" "a change to $f"
done
evil mv outside pkgs/by-name/to/toy/outside
evil commit -qm "toy: 0.2.9 -> 0.2.10"
tampered "changed files outside" "a file moved into the package"
exit 0
fi

evil commit -q --allow-empty -m side
side=$(evil rev-parse HEAD)
evil checkout -q --detach "$start"
evil merge -q --no-ff -m merge "$side"
tampered "is not one commit on" "a merge"

# A tree that no list of changed files shows.
evil_tree() { # <added root entry>
  evil reset -q --hard "$(evil commit-tree -p "$start" -m "toy: 0.2.9 -> 0.2.10" \
    "$( (evil ls-tree "$start"; printf '%b\n' "$1") | evil mktree)")"
}
empty=$(evil mktree </dev/null)
evil_tree "040000 tree $empty\t.github"
tampered "changed the tree outside" "an empty directory outside the package"

mv "$RUNNER_TEMP/series.bundle" "$tmp/good.bundle"
git clone -q --bare "$tmp/evil" "$RUNNER_TEMP/series.bundle"
refused "is not a file" "a repository in place of the bundle"
rm -rf "${RUNNER_TEMP:?}/series.bundle"
mv "$tmp/good.bundle" "$RUNNER_TEMP/series.bundle"
echo "series_head=--upload-pack=touch $tmp/ran; git-upload-pack" >>"$GITHUB_OUTPUT"
refused "not commit ids" "an option in place of the commit"
[[ ! -e "$tmp/ran" ]] || fail "ran a command from the update job's output"
exit 0
fi

if [[ "$group" == pushes ]]; then
BROKEN=1 follow || fail "broken package: follow exited non-zero"
if build; then fail "a package that was skipped counted as built"; fi
grep -qF "toy was not built" "$tmp/log" || fail "skipped package was refused for another reason"
echo "ok: a skipped package does not count as built"

# 0.2.10 is newer than 0.2.9 although it sorts lower as text.
follow || fail "newer release: exited non-zero"
[[ $(get changed) == true ]] || fail "missed a newer release"
build || fail "build"
result=$(get result_sha)
push || fail "push-series"
[[ $(get pushed) == true ]] || fail "a push was not reported"
[[ $(tip) == "$result" && $(git -C "$tmp/fork.git" rev-parse metacraft^) == "$start" ]] || fail "not one commit on the old tip"
[[ $(git -C "$tmp/fork.git" log -1 --format=%s metacraft) == "toy: 0.2.9 -> 0.2.10" ]] || fail "commit subject"
[[ $(git -C "$tmp/fork.git" show metacraft:pkgs/by-name/to/toy/version) == 0.2.10 ]] || fail "pushed version"
echo "ok: builds and pushes one commit for a newer release"
exit 0
fi

# Somebody pushes while the package is being built: their commit stays.
follow || fail "second release: exited non-zero"
git -C "$tmp/seed" pull -q "$tmp/fork.git" metacraft
git -C "$tmp/seed" commit -q --allow-empty -m theirs
git -C "$tmp/seed" push -q "$tmp/fork.git" metacraft
theirs=$(tip)
push || fail "push-series after somebody else's push"
[[ $(get pushed) == false && $(tip) == "$theirs" ]] || fail "overwrote a push made during the build"
echo "ok: stands back when the branch moved during the build"

# Somebody pushes after push-series has looked and before git connects: only a
# push that is not forced leaves their commit alone. A `git` in front of the
# real one makes their push at exactly that point.
follow || fail "third run: exited non-zero"
git -C "$tmp/seed" commit -q --allow-empty -m "theirs, later"
real_git=$(command -v git)
mkdir "$tmp/bin"
cat >"$tmp/bin/git" <<H
#!/usr/bin/env bash
for arg; do
  if [[ "\$arg" == push ]]; then "$real_git" -C "$tmp/seed" push -q "$tmp/fork.git" metacraft; break; fi
done
exec "$real_git" "\$@"
H
chmod +x "$tmp/bin/git"
if PATH="$tmp/bin:$PATH" push; then fail "a push that lost the race passed"; fi
[[ $(tip) == $(git -C "$tmp/seed" rev-parse HEAD) ]] || fail "overwrote a push made during ours"
grep -qE 'rejected' "$tmp/log" || fail "the push failed for another reason"
echo "ok: never overwrites a push made at the same moment"
