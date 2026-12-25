# metacraft-labs/nixpkgs

A fork of [NixOS/nixpkgs](https://github.com/NixOS/nixpkgs) that carries the
released packages of [Metacraft Labs](https://metacraft-labs.com) on top of
every popular upstream channel. For Nix users, this fork is the package
repository: there is nothing else to download.

This branch (`metacraft-ci`, the default) holds only this README and the
automation. The packages live on the channel branches below.

## Channels

Each channel branch is **named after the upstream channel it tracks, plus the
suffix `-metacraft`**, and is that upstream channel plus our packages. Pick the
one that matches the nixpkgs you already use.

| Branch | Tracks upstream | Built and checked on | Status |
|---|---|---|---|
| [`nixos-unstable-metacraft`](../../tree/nixos-unstable-metacraft) | `nixos-unstable` | x86_64-linux | active |
| [`nixpkgs-unstable-metacraft`](../../tree/nixpkgs-unstable-metacraft) | `nixpkgs-unstable` | x86_64-linux, aarch64-darwin | active |
| [`nixos-26.05-metacraft`](../../tree/nixos-26.05-metacraft) | `nixos-26.05` | x86_64-linux | active |
| [`nixpkgs-26.05-darwin-metacraft`](../../tree/nixpkgs-26.05-darwin-metacraft) | `nixpkgs-26.05-darwin` | aarch64-darwin | active |

`channels.json` is the authoritative list: it names the upstream channels, and
`"branchSuffix"` turns each into its branch. NixOS 25.11 and older are out of
upstream support, so no branch is kept for them.

Consume a channel branch (through `flake.lock`, `nix-channel` or `nix profile`);
never branch from it or commit to it. Every sync rewrites it.

### Branch names: the transition from the unsuffixed names

Until 2026-10-02 the channel branches carried the bare upstream names
(`nixos-unstable`, `nixpkgs-unstable`, `nixos-26.05`, `nixpkgs-26.05-darwin`).
The [branching policy](https://github.com/metacraft-labs/metacraft-dev-guidelines/blob/latest/policies/branching-policy.md#nixpkgs-forks-upstream-channel-metacraft-branches-2026-10-02)
now names them `<upstream-channel>-metacraft`.

**The old names were frozen on 2026-10-20.** From 2026-10-02 until
2026-10-17 each sync pushed the same revision to `<channel>-metacraft` and to
the unsuffixed `<channel>` in one atomic push, and archived it under both. On
2026-10-20 the `legacyBranches` flag in `channels.json` was turned off
(`"publish": false`, commit `faf40d2`), so only the `-metacraft` branches move
now. Use the `-metacraft` names.

The old branches are not deleted, because a user's `flake.lock` or channel may
still name them. Each one stays at its final tip, which is also tagged
`archive/branch/<name>`:

| Old name | Frozen at | Same revision as |
|---|---|---|
| `nixos-unstable` | `5bd1fecc1df5474fdd38db00fb296f95f183463b` | `nixos-unstable-metacraft` on 2026-10-20 |
| `nixpkgs-unstable` | `b95be3b194817ec25e73a35c868eb61fd71fe397` | `nixpkgs-unstable-metacraft` on 2026-10-20 |
| `nixos-26.05` | `9e653044fec7c25055b7f39ff89602ec634f56e8` | `nixos-26.05-metacraft` on 2026-10-20 |
| `nixpkgs-26.05-darwin` | `6a7bac9af83ab4281d239f607d83fa5abe8e6778` | `nixpkgs-26.05-darwin-metacraft` on 2026-10-20 |

## Packages

| Attribute | Version | Platforms | Upstream status |
|---|---|---|---|
| `reprobuild` (`repro`) | newest published release (0.2.36 on 2026-12-25) | x86_64-linux, aarch64-darwin (checked); aarch64-linux (declared) | not submitted: builds with a fork of the Nim compiler |
| `codetracer` (`ct`) | 25.11.1 | x86_64-linux | not submitted: prebuilt unfree binary |
| `gosti` (`vm-harness` alias) | 0.1.2 | x86_64-linux, aarch64-darwin | qualified binary package; upstream submission pending |
| `io-mon` | 0.1.1 | x86_64-linux, aarch64-darwin | qualified binary package; upstream submission pending |
| `runquota` (`runquotad` daemon) | 0.1.3 | x86_64-linux, aarch64-darwin | qualified binary package; upstream submission pending |

The Gosti, io-mon and RunQuota versions above are verified on all four channel
branches by
[run 37233823584](https://github.com/metacraft-labs/nixpkgs/actions/runs/37233823584)
at automation commit `b100c929`, using canonical package source `bfd724d226a6`.
All 19 required jobs pass: planning, four rebases, five builds, four publications
and five live installation checks. The live checks compare installed payloads
and exercise real commands on Linux x86_64 and macOS ARM64. Each package's
`package.nix` explains its upstreaming status.

## Installing

**NixOS with flakes** (use the branch named like your system's `nixpkgs`):

```nix
{
  inputs.metacraft.url = "github:metacraft-labs/nixpkgs/nixos-26.05-metacraft";

  outputs = { nixpkgs, metacraft, ... }: {
    nixosConfigurations.my-host = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ({ pkgs, ... }: {
          environment.systemPackages = [
            metacraft.legacyPackages.${pkgs.stdenv.hostPlatform.system}.reprobuild
          ];
        })
      ];
    };
  };
}
```

Updates arrive with `nix flake update metacraft` and `nixos-rebuild switch`.

**NixOS with channels:**

```sh
sudo nix-channel --add https://github.com/metacraft-labs/nixpkgs/archive/nixos-26.05-metacraft.tar.gz metacraft
sudo nix-channel --update metacraft
```

```nix
# /etc/nixos/configuration.nix
{ pkgs, ... }:
let metacraft = import <metacraft> { inherit (pkgs.stdenv.hostPlatform) system; };
in { environment.systemPackages = [ metacraft.reprobuild ]; }
```

Updates arrive with `nixos-rebuild switch --upgrade`.

**Nix on any other Linux, or macOS:**

```sh
nix profile install github:metacraft-labs/nixpkgs/nixpkgs-unstable-metacraft#reprobuild
nix profile upgrade --all     # later, to update
```

`codetracer` is unfree: set `nixpkgs.config.allowUnfree = true`, or
`NIXPKGS_ALLOW_UNFREE=1` together with `--impure` on the command line. It runs
its AppImage inside bubblewrap, which needs unprivileged user namespaces; on
Ubuntu 24.04 and later these are restricted by AppArmor
(`kernel.apparmor_restrict_unprivileged_userns`).

There is no binary cache for these branches yet: the first install builds
`reprobuild` and its Nim compiler from source (about 15 minutes on 4 cores).

Never install from a product repository's own flake at `dev`: that is
unreleased code under a release's name.

## How the fork works

### One source of truth: the `metacraft` branch

[`metacraft`](../../tree/metacraft) is upstream `nixos-unstable` plus **one
clean commit series**: the commits that add or update our packages, and
nothing else. It may only touch `pkgs/by-name/`; the automation refuses to run
otherwise. The series is exactly what `metacraft` has that upstream `master`
does not (their merge base is where it starts), so no marker commit or
separate base ref is needed.

Every channel branch is **generated** from it: the series rebased onto that
upstream channel. Nobody commits to a channel branch directly; a commit there
is overwritten by the next sync. Publishing a rebased channel branch is a
force-update, which the branching policy allows for the `-metacraft` branches
of a nixpkgs fork only, and only through this automation.

Why a rebased series and not merges or a patch directory:

- **The delta stays reviewable.** `git log upstream/nixos-unstable..metacraft`
  is our whole difference from upstream, one commit per change, in the form
  an upstream PR takes. Merges would bury it under upstream history.
- **It is a real nixpkgs tree.** Packages are developed and tested with the
  ordinary tools (`nix build .#reprobuild`), which a patch directory kept
  outside the tree would not allow.
- **One series, many channels.** Carrying packages per channel branch is how
  the delta drifts apart; generating every channel from one series cannot.

### Following releases

[`.github/workflows/follow-releases.yml`](.github/workflows/follow-releases.yml)
runs **daily at 02:23 UTC**, before the channel sync, and on demand. For each
package in `channels.json`'s `followReleases` (today `reprobuild`) it runs the
package's `update.sh` on `metacraft`, builds and smoke-tests the result on
x86_64-linux, and pushes one `<package>: <old> -> <new>` commit to `metacraft`
only when that is green. The channel sync then builds it on every channel and
system before users get it. Only published GitHub releases count: a tag whose
release run failed is not picked up, and a package never moves to an older
version.

A failure changes nothing and opens the issue `Release update failed:
<package>`, which the next good run closes. The usual cause is a release that
needs a new source input; `update.sh` names it.

### The automation

[`.github/workflows/sync-channels.yml`](.github/workflows/sync-channels.yml)
runs **daily at 04:23 UTC** and on demand. For each channel in
`channels.json`, independently
([`sync-channel.yml`](.github/workflows/sync-channel.yml)):

1. **rebase** the series onto the upstream channel head. A conflict fails
   the channel.
2. **build** every package the series touches, on each system the channel
   serves (GitHub-hosted `ubuntu-latest` and `macos-latest`). A package whose
   `meta.platforms` excludes a system is skipped there. The packages' own
   checks run as part of the build (`reprobuild` checks that `repro
   --version` reports the packaged version), and then
   [`scripts/smoke.sh`](scripts/smoke.sh) uses each package: on Linux,
   `repro build` builds and runs a C/Make example project.
3. **publish** only if every build of that channel is green: force-push
   `<channel>-metacraft` (and, while `legacyBranches.publish` is `true`, the
   unsuffixed `<channel>`) in one atomic push, with a lease on the tip each had when the
   run started. **A broken rebase or build never replaces a working branch.**
   Each published revision is also kept under
   `refs/archive/<branch>/<timestamp>` for every name it is published under, so
   the revision a user's `flake.lock` names stays fetchable after the branch
   moves on. These refs are never deleted. The step then reads every pushed
   ref back from GitHub.

4. **verify** the published branch the way a user installs from it:
   `nix build github:metacraft-labs/nixpkgs/<channel>-metacraft#<package>`, then
   `nix profile install` into a throwaway profile and the same smoke test.
   While `legacyBranches.publish` is `true` it also checks that the unsuffixed
   name resolves to the same revision. A failure here cannot un-publish, so it opens
   the channel's issue.

After `nixos-unstable-metacraft` publishes, `metacraft` itself is moved onto
the same upstream commit (again with a lease, so a push made during the run wins).
Pull it with `git pull --rebase`.

A channel whose rebase or build fails **opens an issue** labelled
[`upstream-sync`](../../issues?q=label%3Aupstream-sync), titled
`Channel sync failed: <channel>` (the upstream channel name); later failures
comment on it, and the next
successful publish closes it. A new upstream NixOS release that
`channels.json` does not list opens `New NixOS release: nixos-YY.MM`.

`scripts/sync.sh` holds every step, so a run can be reproduced locally:

```sh
scripts/sync.sh plan                     # prints series_base, series_len, series_head
export SERIES_BASE=… SERIES_LEN=… SERIES_HEAD=…
scripts/sync.sh rebase nixos-26.05       # upstream channel name; prints upstream_sha, result_sha
export UPSTREAM_SHA=… RESULT_SHA=…
scripts/sync.sh checkout && scripts/sync.sh build x86_64-linux   # tree in /tmp/nixpkgs
```

Channel pushes use a write deploy key of this repository (secret
`CHANNEL_PUSH_KEY`). The workflow's own `GITHUB_TOKEN` cannot be used: GitHub
refuses a token-authenticated push whose commits change `.github/workflows/`,
and every rebase onto a newer upstream carries upstream's workflow changes.

**Only this automation moves a channel branch.** Since 2026-10-04 the
repository ruleset `metacraft-channel-branches` covers `refs/heads/*-metacraft`.
It refuses creation, update, force-update and deletion to everyone,
administrators included, except the repository's deploy keys. `CHANNEL_PUSH_KEY`
is the fork's only write deploy key. GitHub's deploy-key bypass covers every
deploy key of a repository, so adding another write deploy key would widen the
exception: don't. The ruleset does not cover `metacraft` or the unsuffixed
transition names. A second ruleset, `forbidden-branches`, refuses `agents` and
`agents-to-dev-*`: agent work lands on `metacraft`. Both come from the
organization's governance root in `infra`
(`terraform/github/metacraft-governance-prod/`): the channel ruleset from
`governance.nix`, the fork's `forbidden-branches` entry from
`forbidden-branches-config.nix`. Change them there, not in the repository
settings.

## Maintaining packages

**Releasing a new version** is part of the release (a release is not done
while a NixOS user cannot get it). `reprobuild` follows its releases by itself
(see "Following releases"); the steps below are for the other packages, and for
not waiting until the next daily run:

```sh
git clone --depth=20 --branch metacraft https://github.com/metacraft-labs/nixpkgs
cd nixpkgs
pkgs/by-name/re/reprobuild/update.sh 0.2.6     # or: codetracer/update.sh 26.09.1
nix build .#reprobuild && ./result/bin/repro --version
git commit -am 'reprobuild: 0.2.5 -> 0.2.6'
git push origin metacraft
gh workflow run sync-channels.yml -R metacraft-labs/nixpkgs   # don't wait for the daily run
```

Gosti, io-mon and RunQuota pin the GitHub archive in `release.json`; run their
`update.py VERSION` to check the release checksum manifest and refresh both
platform pins. Their complete payloads live unchanged under `libexec/<product>`.
Linux uses an FHS wrapper, which requires unprivileged user namespaces, as
CodeTracer does. macOS uses direct command links and preserves release
signatures. The channel gate compares every payload file and exercises Gosti's
noop backend, io-mon's real file capture and RunQuota's real daemon/client lease,
both before publication and after installation into a temporary profile.

Reprobuild and CodeTracer each have an `update.sh` (also their `passthru.updateScript`).
Run without a version, it takes the latest published GitHub release.
`reprobuild/update.sh` copies the release's own build recipe verbatim from
the tag and regenerates `pins.json` from the tag's `flake.lock`. If a release
adds a source input the package does not pass yet, it stops and says so: map it
in `pins.json`, or list it under `unusedInputs` if the recipe does not take it.

**Adding a package:** add `pkgs/by-name/<xx>/<name>/package.nix` to
`metacraft` in its own commit (`<name>: init at <version>`), with a comment
saying why it is not upstream yet (see below). The next sync carries it to
every channel.

## Upstreaming: the fork is a waiting room

When a package is accepted into upstream nixpkgs, **it is removed from this
fork** in the same change that moves the channels past the upstream commit
carrying it, so no user sees it disappear before it reappears. In practice the
rebase then conflicts (both sides add the same file) and the sync opens an
issue: drop the package's commits from `metacraft` and re-run the workflow.

Every package here is therefore one of:

1. waiting on an open upstream PR (linked in its `package.nix`);
2. genuinely unsuitable for upstream (the reason is in its `package.nix`);
3. a bug in this process, if it is neither.

## Adding and retiring channels

A new NixOS release (`nixos-YY.MM` with its `nixpkgs-YY.MM-darwin`) is added
to `channels.json` with `"status": "active"`; the next run creates both
branches, `nixos-YY.MM-metacraft` and `nixpkgs-YY.MM-darwin-metacraft`.
When upstream stops supporting a release, set its entries to
`"status": "deprecated"`: the branch is no longer synced, and is **not
deleted**, because a user's `flake.lock` may still name it. List it in the
table above as deprecated.

## Other branches

- `metacraft`: where our packages are authored (see above).
- `nixos-unstable`, `nixpkgs-unstable`, `nixos-26.05`, `nixpkgs-26.05-darwin`:
  the old bare channel names, published alongside the `-metacraft` branches
  until 2026-10-17 and frozen on 2026-10-20 (see "Branch names").

**Retired branches** keep their last tip as the tag `archive/branch/<name>`,
so a revision a lock file names stays fetchable. On 2026-10-03:

- `metacraft-labs-packages-2026-06-04` (`06a4933d0d186ce7f63cff8df4c2063574fc21ee`)
  and `reprobuild-m4` (`bc755f3034ad75df6a9bfa4c67fa187bbd3f0dc3`), snapshots
  from before the channel branches existed, were tagged and deleted. The
  packages they carried are superseded by the series on `metacraft`.
- `master` (`15869aa3b532ebbf7561bea7932ddcd19b21c75e`), an unmaintained mirror
  of an upstream `master` commit that carried nothing of ours, was deleted.
