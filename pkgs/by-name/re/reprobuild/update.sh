#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash coreutils curl jq git nix gnused
# shellcheck shell=bash
#
# Update the reprobuild package to a published release.
#
#   pkgs/by-name/re/reprobuild/update.sh            # latest GitHub release
#   pkgs/by-name/re/reprobuild/update.sh 0.2.6      # a specific release
#   pkgs/by-name/re/reprobuild/update.sh --print-latest   # only name the latest
#
# Also reachable as `passthru.updateScript` (nixpkgs' maintainers/scripts/update.nix).
#
# What it does, all from the release tag of metacraft-labs/reprobuild:
#   1. copies nix/pkgs/by-name/re/reprobuild/{package,nim-fork}.nix verbatim
#      to ./reprobuild.nix and ./nim-fork.nix (the build recipe the release
#      itself was built with);
#   2. regenerates ./pins.json from the tag's flake.lock: every source input
#      the recipe takes, with its rev and a fixed-output hash computed for
#      `fetchFromGitHub`, plus the tag's own rev and hash. "runquotaSources"
#      is resolved the same way from the flake.lock of the RunQuota revision
#      the tag pins (see ./runquota-tools.nix).
#
# It fails loudly (and changes nothing) when the tag's flake.lock grows a
# `*-src` input that pins.json neither maps to a recipe argument nor lists in
# "unusedInputs" (inputs only the flake's own checks and dev shell read): that
# means the recipe may have gained a dependency, and ./package.nix must pass it
# through. The same holds for every non-flake input of RunQuota's flake.lock.
# Inputs of the tag not named `*-src` are not compared: the recipe's own
# default pin is used for `stackable-hooks-macos-tools`.
set -euo pipefail

owner=metacraft-labs
repo=reprobuild
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
pins="$here/pins.json"
nixcmd=(nix --extra-experimental-features "nix-command flakes")

# The newest published release that is not a pre-release. The web redirect names
# it without the API's anonymous rate limit. A tag without a release is not one.
latest_release() {
  local url
  url=$(curl -fsS -o /dev/null -w '%{redirect_url}' "https://github.com/$owner/$repo/releases/latest")
  [[ "$url" == */releases/tag/v* ]] || { echo "no latest release of $owner/$repo (got '$url')" >&2; return 1; }
  echo "${url##*/tag/}"
}

if [[ "${1:-}" == --print-latest ]]; then
  latest=$(latest_release)
  echo "${latest#v}"
  exit 0
fi

version="${1:-${UPDATE_NIX_NEW_VERSION:-}}"
if [[ -z "$version" ]]; then
  version=$(latest_release)
fi
version="${version#v}"
tag="v$version"

old_version=$(jq -r .version "$pins")
echo "reprobuild: $old_version -> $version ($tag)" >&2

rev=$(git ls-remote "https://github.com/$owner/$repo" "refs/tags/$tag^{}" | cut -f1)
if [[ -z "$rev" ]]; then
  rev=$(git ls-remote "https://github.com/$owner/$repo" "refs/tags/$tag" | cut -f1)
fi
[[ -n "$rev" ]] || { echo "tag $tag not found in $owner/$repo" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
raw="https://raw.githubusercontent.com/$owner/$repo/$rev"
curl -fsSL "$raw/flake.lock" -o "$work/flake.lock"
curl -fsSL "$raw/nix/pkgs/by-name/re/reprobuild/package.nix" -o "$work/reprobuild.nix"
curl -fsSL "$raw/nix/pkgs/by-name/re/reprobuild/nim-fork.nix" -o "$work/nim-fork.nix"
curl -fsSL "$raw/reprobuild.nimble" -o "$work/reprobuild.nimble"

nimble_version=$(sed -n 's/^version *= *"\(.*\)".*/\1/p' "$work/reprobuild.nimble")
if [[ "$nimble_version" != "$version" ]]; then
  echo "$tag carries reprobuild.nimble version $nimble_version, not $version" >&2
  exit 1
fi

# Every `*-src` root input of the tag's lock must be mapped in pins.json.
jq -r '.nodes.root.inputs | keys[] | select(endswith("-src"))' "$work/flake.lock" |
  sort >"$work/lock-inputs"
jq -r '([.sources[], .nimForkSources[]] | .[].input), .unusedInputs[]' "$pins" |
  sort -u >"$work/mapped-inputs"
unmapped=$(comm -23 "$work/lock-inputs" "$work/mapped-inputs")
if [[ -n "$unmapped" ]]; then
  echo "error: $tag's flake.lock has source inputs that pins.json does not map:" >&2
  echo "$unmapped" | sed 's/^/  /' >&2
  echo "Add each to pins.json (sources or nimForkSources) under the recipe argument" >&2
  echo "that reprobuild's flake.nix passes it as, or to unusedInputs if the recipe" >&2
  echo "does not take it." >&2
  exit 1
fi

# prefetch <owner> <repo> <rev> <submodules:true|false> -> SRI hash that
# fetchFromGitHub produces for the same arguments.
prefetch() {
  local url
  if [[ "$4" == true ]]; then
    url="git+https://github.com/$1/$2?rev=$3&submodules=1"
  else
    url="github:$1/$2/$3"
  fi
  "${nixcmd[@]}" flake prefetch --json "$url" | jq -r .hash
}

# resolve_one <section> <argument> <flake.lock> -> {"<argument>": {pin}} on stdout
resolve_one() {
  local section=$1 name=$2 lock=$3 input sub node type url o r rev_ hash locked_hash
  input=$(jq -r ".${section}[\"$name\"].input" "$pins")
  sub=$(jq -r ".${section}[\"$name\"].fetchSubmodules // false" "$pins")
  node=$(jq -r --arg i "$input" '.nodes.root.inputs[$i] // empty' "$lock")
  [[ -n "$node" ]] || { echo "$input: mapped in pins.json but no longer a locked input" >&2; return 1; }
  type=$(jq -r --arg n "$node" '.nodes[$n].locked.type' "$lock")
  rev_=$(jq -r --arg n "$node" '.nodes[$n].locked.rev' "$lock")
  case "$type" in
    github)
      o=$(jq -r --arg n "$node" '.nodes[$n].locked.owner' "$lock")
      r=$(jq -r --arg n "$node" '.nodes[$n].locked.repo' "$lock")
      ;;
    git)
      url=$(jq -r --arg n "$node" '.nodes[$n].locked.url' "$lock")
      url="${url%.git}"
      [[ "$url" == https://github.com/* ]] || { echo "$input: not a GitHub source ($url)" >&2; return 1; }
      o=$(cut -d/ -f4 <<<"$url")
      r=$(cut -d/ -f5 <<<"$url")
      ;;
    *) echo "$input: unsupported lock type $type" >&2; return 1 ;;
  esac
  hash=$(prefetch "$o" "$r" "$rev_" "$sub")
  [[ "$hash" == sha256-* ]] || { echo "$input: prefetching $o/$r@$rev_ gave no hash" >&2; return 1; }
  locked_hash=$(jq -r --arg n "$node" '.nodes[$n].locked.narHash // empty' "$lock")
  if [[ -n "$locked_hash" && "$locked_hash" != "$hash" ]]; then
    echo "note: $input: fetchFromGitHub hash $hash differs from lock narHash $locked_hash" >&2
  fi
  echo "  $name <- $o/$r@${rev_:0:12}" >&2
  jq -n --arg k "$name" --arg i "$input" --arg o "$o" --arg r "$r" \
    --arg rev "$rev_" --arg h "$hash" --argjson s "$sub" \
    '{($k): ({input: $i, owner: $o, repo: $r, rev: $rev, hash: $h}
              + (if $s then {fetchSubmodules: true} else {} end))}'
}

# resolve <section> <flake.lock> -> the section with fresh pins, on stdout.
# The sources are independent downloads, so they are fetched side by side.
resolve() {
  local section=$1 lock=$2 name pid pids=() failed=0
  mkdir "$work/$section"
  for name in $(jq -r ".$section | keys[]" "$pins"); do
    resolve_one "$section" "$name" "$lock" >"$work/$section/$name.json" &
    pids+=($!)
  done
  for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
  [[ "$failed" == 0 ]] || { echo "error: could not resolve every pin in $section" >&2; return 1; }
  jq -s 'add' "$work/$section"/*.json
}

src_hash=$(prefetch "$owner" "$repo" "$rev" false)
[[ "$src_hash" == sha256-* ]] || { echo "error: prefetching $tag gave no hash" >&2; exit 1; }
sources=$(resolve sources "$work/flake.lock")
nim_sources=$(resolve nimForkSources "$work/flake.lock")

runquota=$(jq -r '.runquotaSrc | "\(.owner)/\(.repo)/\(.rev)"' <<<"$sources")
curl -fsSL "https://raw.githubusercontent.com/$runquota/flake.lock" -o "$work/runquota.lock"
jq -r '.nodes as $n | .nodes.root.inputs | to_entries[]
       | select((.value | type) == "string" and $n[.value].flake == false) | .key' \
  "$work/runquota.lock" | sort >"$work/runquota-inputs"
jq -r '.runquotaSources[].input, .unusedRunquotaInputs[]' "$pins" | sort -u >"$work/runquota-mapped"
unmapped=$(comm -23 "$work/runquota-inputs" "$work/runquota-mapped")
if [[ -n "$unmapped" ]]; then
  echo "error: RunQuota's flake.lock has source inputs that pins.json does not map:" >&2
  echo "$unmapped" | sed 's/^/  /' >&2
  echo "Add each to pins.json's runquotaSources and to runquota-tools.nix, or to" >&2
  echo "unusedRunquotaInputs if RunQuota's packages.default does not use it." >&2
  exit 1
fi
runquota_sources=$(resolve runquotaSources "$work/runquota.lock")

jq -n --arg v "$version" --arg rev "$rev" --arg h "$src_hash" \
  --argjson s "$sources" --argjson n "$nim_sources" --argjson q "$runquota_sources" \
  --argjson u "$(jq .unusedInputs "$pins")" --argjson w "$(jq .unusedRunquotaInputs "$pins")" \
  '{version: $v, src: {owner: "metacraft-labs", repo: "reprobuild", rev: $rev, hash: $h},
    sources: $s, nimForkSources: $n, runquotaSources: $q,
    unusedInputs: $u, unusedRunquotaInputs: $w}' >"$work/pins.json"

header() {
  cat <<EOF
# Synced verbatim from metacraft-labs/reprobuild $tag ($rev)
#   nix/pkgs/by-name/re/reprobuild/$1
# by ./update.sh. Do not edit here: change it in reprobuild, release, re-run
# ./update.sh. ./package.nix passes the sources from ./pins.json, so their
# defaults below are not used; only macosToolsSrc keeps its default.

EOF
}
# Written beside their targets first, so an interrupted run leaves whole files.
{ header package.nix; cat "$work/reprobuild.nix"; } >"$here/.reprobuild.nix.new"
{ header nim-fork.nix; cat "$work/nim-fork.nix"; } >"$here/.nim-fork.nix.new"
cp "$work/pins.json" "$here/.pins.json.new"
for f in reprobuild.nix nim-fork.nix pins.json; do mv "$here/.$f.new" "$here/$f"; done
echo "reprobuild: updated to $version" >&2
