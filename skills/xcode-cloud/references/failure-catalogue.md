# Failure catalogue

Symptom-indexed. Every entry here was paid for by a failed build — each one
records the log line you actually see, what it really means, and the fix.

**This file is append-only and shared across projects.** When you diagnose a new
Xcode Cloud failure whose cause is *not* specific to one repo, add an entry in
the same shape. See "Recording what you learn" in `SKILL.md` for which tier a
learning belongs in.

Grep it by the literal error text before theorising — several of these look like
something else entirely.

---

## `Unable to load contents of file list: '/Target Support Files/…'`

```
Unable to load contents of file list:
  '/Target Support Files/Pods-<App>/Pods-<App>-frameworks-Release-output-files.xcfilelist'
```

**Read the leading slash.** Those paths are written in `project.pbxproj` as
`${PODS_ROOT}/Target Support Files/…`, so an absolute path starting at
`/Target Support Files` means `PODS_ROOT` expanded to an empty string. Two
causes, and only two:

1. Pods were never installed — no post-clone script, or it failed, or it is not
   executable.
2. The workflow builds `<App>.xcodeproj` instead of `<App>.xcworkspace`, so
   `Pods-<App>.release.xcconfig` never gets applied.

Cause 2 produces an identical error with pods installed perfectly. **Check it
first** — it is one dropdown in the workflow, and the log gives you no hint
which of the two you are looking at.

## The post-clone script never ran at all

No output from it anywhere in the log, and the archive fails as though it does
not exist. Three requirements, all silent when unmet:

- The directory must be named `ci_scripts` and must sit **next to the workspace**
  (`ios/ci_scripts/` for a standard RN layout), not at the repo root.
- The file must be committed **executable** (`git update-index --chmod=+x`). A
  non-executable `ci_post_clone.sh` is skipped without a word, which looks
  exactly like the file not being there.
- The commit must be **pushed**. Xcode Cloud only ever builds pushed commits;
  a local commit does nothing.

## `node: command not found` in "Bundle React Native code and images"

Post-clone installed node fine and printed a version, then the build phase
cannot find it. `ios/.xcode.env` resolves node with `command -v node`, and
Homebrew's `node@NN` formulae are **keg-only** — not on the PATH of the shell
that runs the build phase. Environment exported in post-clone does not reach
`xcodebuild`; it runs in a separate process.

Write the absolute path to a file instead:

```sh
printf 'export NODE_BINARY=%s\n' "$(command -v node)" > "$IOS_DIR/.xcode.env.local"
```

Generalise the lesson: **anything the build phases need must be written to a
file, never exported.**

## `corepack: command not found` during install

```
ci_post_clone.sh: line 52: corepack: command not found
Command exited with non-zero exit-code: 127
```

Node installed cleanly and printed its version two lines earlier, which is what
makes this read as a PATH problem. It is not. **Node 25 removed corepack from
the distribution** — deprecated in 24, unbundled in 25 — so any build image on
node 25 or newer has node, npm, and no corepack at all. A laptop that still
works is one that got corepack from somewhere else; on Homebrew that is the
separate `corepack` formula, which is easy to forget you ever installed.

The template now installs the official nodejs.org build of node 22, which still
bundles corepack. On node 25 or newer, install corepack separately, for example
from Homebrew:

```sh
brew install corepack cocoapods
```

**Both the install and `corepack enable` are load-bearing.** The formula links
only `corepack` itself — the `yarn` and `pnpm` shims are created by
`corepack enable`, so installing the formula and then calling `yarn` directly
still fails.

Do not reach for `brew install yarn` instead: that formula is yarn **1.x**, and
a repo with `packageManager: yarn@4.x` needs corepack to fetch the pinned
version. If corepack itself ever goes away, the escape hatch is committing a
yarn release under `.yarn/releases/` and setting `yarnPath` in `.yarnrc.yml`,
which removes the dependency entirely.

## `Error: Failed to download resource` during `brew install`, then every formula installs

```
✘ Bottle simdutf (9.6.0)
Error: Failed to download resource "simdutf"
curl: (35) Recv failure: Connection reset by peer
…
🍺  /opt/homebrew/Cellar/corepack/0.37.0: 69 files, 576.9KB
```

The log **ends on a successful install**, which is the misleading part: the last
line is a beer mug and nothing after it explains the failure. Look higher up for
the `✘`. Homebrew fetches bottles in parallel and marks the whole run as failed
when one download fails. It then fetches that bottle again and pours everything,
but still exits 1, and `set -e` ends post-clone before `node --version` prints.

Not specific to the formula named: any bottle from ghcr.io can be the one that
resets. Run `brew install` in a retry loop, as `ci_post_clone.sh` does. A second
run finds the formulae installed, only warns, and exits 0. Do not use
`|| true`, which also hides an install that really failed.

Observed 31.12.2026.

## `Error: async hook stack has become corrupted` during install

```
Error: async hook stack has become corrupted (actual: 4, expected: 4)
  node::worker::Worker::Run …
  node::worker::MessagePort::OnMessage …
```

Yarn extracts archives on worker threads by default (`taskPoolMode: workers`),
which walks into an `async_hooks` corruption bug in node 22 and kills the
install partway through the fetch step. Nothing in the project causes it — which
is why a laptop on a newer node never reproduces it.

`YARN_TASK_POOL_MODE=async` moves that work onto the event loop: a few seconds
slower, and it does not crash. Keep it in the CI script rather than
`.yarnrc.yml` so local installs keep the faster path. The other cure is a newer
node — worth retesting whenever the pinned version moves.

## `curl: (35) Recv failure` inside `pod install`

```
[ReactNativeDependencies] Cache miss: downloading reactnative-dependencies-<ver>-release.tar.gz
curl: (35) Recv failure: Connection reset by peer
[!] Invalid `Podfile` file: [ReactNativeDependencies] Failed to download … Aborting.
```

For RN 0.86+, `pod install` also downloads **four** prebuilt tarballs from Maven
Central, each with a bare single-shot `curl` and no `--retry`. One connection
reset on Apple's runner kills the whole archive.

The Rosetta2 / `arch -arm64` advice CocoaPods prints underneath is a **red
herring** — the real line is the `curl: (35)`.

They come from two different scripts, which is the trap: fixing one leaves the
other.

| Artifact | Script | Cache file |
| --- | --- | --- |
| `dependencies`, debug + release | `rndependencies.rb` | `reactnative-dependencies-<ver>-<type>.tar.gz` |
| `core`, debug + release | `rncore.rb` | `reactnative-core-<ver>-<type>.tar.gz` |

The `core` pair is loaded later, from `React-Core-prebuilt.podspec`, so it fails
*after* codegen and the log looks much further along:

```
[ReactNativeCore] Cache miss: downloading reactnative-core-<ver>-debug.tar.gz
[!] Failed to load 'React-Core-prebuilt' podspec:
```

Both check the same shared cache first (`~/Library/Caches/ReactNative/`, SHA1
verified against the Maven `.sha1` sibling), so seeding all four before
`pod install` with a retrying curl fixes both at once — see
`ci_post_clone.sh`. One tarball landing while the next resets is the classic
signature.

This is a resilience layer, **not a guaranteed fix**: if Maven is unreachable
for both the prefetch retries and pod install, re-running the build is still the
move. If a future RN adds a fifth artifact, add one entry to the `for artifact
in` loop — URL and cache filename are both `reactnative-<artifact>-<ver>-<type>`.

Hermes is a **fifth and sixth** download that the four-artifact loop misses:
same shared cache, different coordinate
(`<maven>/com/facebook/hermes/hermes-ios/<ver>/hermes-ios-<ver>-hermes-ios-<type>.tar.gz`,
cached as `hermes-ios-<ver>-<type>.tar.gz`), same bare curl, this time in
`sdks/hermes-engine/hermes-utils.rb`. Its version is **not** RN's: the podspec
reads `sdks/hermes-engine/version.properties`. On RN 0.86 it takes
`HERMES_V1_VERSION_NAME` unless `RCT_HERMES_V1_ENABLED=0`, in which case
`HERMES_VERSION_NAME`. RN 0.87 removed the V1 name and that switch, so there it is
always `HERMES_VERSION_NAME`. A script that asks only for the V1 name finds nothing
on 0.87 and skips Hermes without an error. Read that file rather than hardcoding:
on RN 0.86.0 the two are `250829098.0.14` and `0.17.0`, and only the first appears
in the URL; on 0.87.0 the one name is `250829098.0.16`. Prefetching is safe: a cached
tarball that fails RN's SHA1 check is deleted and re-downloaded, not fatal.

## The tarball prefetch runs clean, and `pod install` downloads them all again

No error, nothing to grep. The prefetch block reports six successful downloads,
and then `pod install` announces `Cache miss` for the same artifacts and fetches
them itself — with the unprotected curl the prefetch existed to avoid. The
resilience layer is doing nothing at all, and the only way you find out is a
reset that kills the archive anyway.

**Below RN 0.86, the prefetch above is aimed at the wrong directory and half of
it is aimed at downloads that never happen.** Two independent differences, both
version-dependent, and neither announces itself:

**1. The cache is under `Pods/`, not `$HOME`.** On RN 0.85, `artifacts_dir()` in
all three scripts resolves to `Pod::Config.instance.project_pods_root`:

| Script | RN 0.85 cache directory |
| --- | --- |
| `rndependencies.rb` | `<ios>/Pods/ReactNativeDependencies-artifacts/` |
| `rncore.rb` | `<ios>/Pods/ReactNativeCore-artifacts/` |
| `sdks/hermes-engine/hermes-utils.rb` | `<ios>/Pods/hermes-engine-artifacts/` |

The shared `~/Library/Caches/ReactNative` location is newer. Seeding the `Pods/`
path from post-clone works — it runs before `pod install`, and CocoaPods only
prunes its own pod target directories, so a hand-created sibling survives. Check
`artifacts_dir()` in the installed copy rather than assuming either layout:

```sh
grep -A3 "def self.artifacts_dir\|^def artifacts_dir" \
  node_modules/react-native/scripts/cocoapods/{rncore,rndependencies}.rb \
  node_modules/react-native/sdks/hermes-engine/hermes-utils.rb
```

**2. Core and dependencies are opt-in, Hermes is not.** On 0.85 both
`setup_rncore` and `setup_react_native_dependencies` gate the Maven lookup on an
environment variable:

```ruby
artifacts_exists = ENV["RCT_USE_PREBUILT_RNCORE"] == "1" && (...)   # rncore.rb
artifacts_exists = ENV["RCT_USE_RN_DEP"] == "1" && (...)            # rndependencies.rb
```

Unset, both fall back to `build_from_source` and download nothing — so four of
the six prefetches are dead weight on a stock 0.85 project. Hermes has no such
flag: `hermes_source_type()` falls through to `DOWNLOAD_PREBUILD_RELEASE_TARBALL`
whenever the Maven artifact exists and none of `REACT_NATIVE_OVERRIDE_HERMES_DIR`
/ `HERMES_ENGINE_TARBALL_PATH` / `BUILD_FROM_SOURCE` is set. **On 0.85 Hermes is
the only live download, and it is the whole reason to keep the block.**

RN 0.86 turns the other two on by default, which is what makes this look like it
has always worked. Gate the core/dependencies prefetch on the same two variables
rather than deleting it — then the block is correct on both sides of the bump,
and it logs that it skipped instead of lying about protecting something.

## `Couldn't determine repo type for URL: https://cdn.cocoapods.org/`

```
[!] Couldn't determine repo type for URL: `https://cdn.cocoapods.org/`: Connection reset by peer - SSL_connect
[!] Do not use "pod install" from inside Rosetta2 (x86_64 emulation on arm64).
```

The Rosetta advice underneath is the same **red herring** that follows the
`curl: (35)` failure above, and it means nothing here either. The real event is
a TLS reset talking to the CocoaPods CDN.

Why that one call is so fragile: `Pod::Source::Manager` only reaches for the
network when no local repo already claims the URL. Then `create_source_with_url`
calls `cdn_url?`, which fetches `https://cdn.cocoapods.org/CocoaPods-version.yml`
through **one bare `OpenURI` call with no retry**, purely to decide whether the
URL is a CDN or a git repo. A fresh Xcode Cloud runner has no `~/.cocoapods` at
all, so every build makes that call, and a single reset aborts the archive.
Everything the CDN source fetches *after* that point retries five times with
backoff (`COCOAPODS_CDN_MAX_NUMBER_OF_RETRIES`) — the probe is the one
unprotected step, which is why this fails before "Analyzing dependencies" gets
anywhere.

Create the repo before `pod install` and the probe never runs, because the
source is then found by URL. That is all `pod repo add-cdn trunk` writes:

```bash
CP_TRUNK_DIR="$HOME/.cocoapods/repos/trunk"
mkdir -p "$CP_TRUNK_DIR"
printf 'https://cdn.cocoapods.org/' > "$CP_TRUNK_DIR/.url"
```

A directory named `trunk` becomes a `TrunkSource`; any other name with a `.url`
file becomes a `CDNSource`. Seeding `CocoaPods-version.yml` beside it with a
retrying curl saves one more round trip but is not what fixes this.

Check whether the repo needs the CDN at all before going further — `SPEC REPOS`
in `Podfile.lock` lists every pod that is not path-based. It is often a single
transitive dependency (for RN apps with `react-native-mmkv`, `MMKVCore`), and
that one line is the whole reason the archive touches the network here.

Beyond this, wrap `pod install` itself in two or three attempts. It is
idempotent, and the hardening above only covers the fetches that are already
known to be unprotected.

## `bigdecimal` fails to compile / `rb_complex_real` redeclaration

```
./missing.h:61:1: error: static declaration of 'rb_complex_real' follows non-static declaration
```

Installing CocoaPods as a **gem** means compiling native extensions on the build
machine, and `bigdecimal` (via `activesupport`, via `cocoapods`) will not build
there.

The mechanism: `extconf.rb` probes for `rb_complex_real` with `have_func`. The
probe answers `no`, so `missing.h` supplies its own `static inline` version — but
Ruby 3.3's headers already declare it, and the two collide. Every `bigdecimal`
release carries that same `#ifndef HAVE_RB_COMPLEX_REAL` fallback, so
**downgrading does not help.** The probe fails because the image already has one
Ruby linked and a second keg-only one installed alongside it: it compiles
against one and resolves symbols against the other. Setting `LDFLAGS`/`CPPFLAGS`
per Homebrew's caveats does not fix it.

`brew install cocoapods` pours a bottle and invokes no compiler, so the failure
mode is structurally impossible. **What you give up is less than it looks** —
`Podfile.lock` pins every pod by exact version and checksum and `pod install`
honours it regardless of which CocoaPods runs. Only the tool version floats.
(Observed on one upgrade, 1.15.2 → 1.17.0: two recomputed podspec checksums, the
`COCOAPODS:` stamp, and eight lines of empty `inputPaths`/`outputPaths` 1.17 no
longer emits. Zero pod versions moved.)

Use the same bottle locally so both sides run the same tool. Note that
`brew install cocoapods` pulls in Homebrew's `ruby` as a dependency, and it takes
precedence over rbenv shims — so `ruby` in the repo may not be the version
`.ruby-version` names.

## bundler installs different gem versions than the lockfile

If you keep bundler anyway: the builders are **x86_64** and a laptop-generated
`Gemfile.lock` lists only `arm64-darwin-*`. Bundler silently re-resolves the
entire dependency graph instead of installing what is locked.

```sh
bundle lock --add-platform x86_64-darwin
```

## `bundle install` changes `CFPropertyList` 3.0.9 to 3.0.8

`CFPropertyList` (via `xcodeproj`, via `cocoapods`) 3.0.9 declares
`required_ruby_version < 3.2`. On Ruby 3.2 or later, Bundler cannot use it, so
a non-frozen `bundle install` writes 3.0.8 back into `Gemfile.lock`. Dependabot
makes the same change, and it is **correct** — do not "fix" it back to 3.0.9.
A frozen install (`BUNDLE_FROZEN` / `--deployment`) of a lockfile with 3.0.9
cannot succeed on that Ruby. The builders' Homebrew Ruby is newer than 3.2.

Check any gem's Ruby range before you argue with Bundler:

```sh
curl -s https://rubygems.org/api/v2/rubygems/CFPropertyList/versions/3.0.9.json \
  | python3 -c "import json,sys; print(json.load(sys.stdin)['ruby_version'])"
```

_Seen 16.10.2026 · Ruby 4.0.6 · cocoapods 1.17.0._

## Exit 65 with no `error:` anywhere in the log

Every target reads green, `grep` for `ld: error`, `Undefined symbols`,
`framework not found` and `clang: error` all come back empty, and the archive
still fails. The reason lives **only in the result bundle**, which Xcode Cloud
offers for download beside the logs:

```bash
xcrun xcresulttool get build-results --path <build>.xcresult
```

```json
"errorCount": 2,
"errors": [
  { "issueType": "Error", "message": "Warning: ", "targetName": "<App>" },
  { "issueType": "Uncategorized",
    "message": "Command Ld emitted errors but did not return a nonzero exit code to indicate failure" }
]
```

Note the first: an **empty** message, `"Warning: "`, classified as an Error. That
is Xcode's linker-diagnostic parser tripping over `ld`'s output and emitting a
malformed entry. `ld` exits 0, the build system sees an error-classified
diagnostic from a command claiming success, refuses to trust it, and fails the
archive — while the same bundle records `"status": "succeeded"` alongside.

What fed the parser was **volume**: thousands of copies of one warning.

```
ld: warning: object file (…libskia.a(…)) was built for newer iOS version (14.0)
    than being linked (12.4)
```

The app target set no `IPHONEOS_DEPLOYMENT_TARGET` and inherited a stale
template value from the project level, while the `Podfile` pins pods to
`min_ios_version_supported` (find the real number in
`node_modules/react-native/scripts/cocoapods/helpers.rb`). Every pod compiled at
one target, every one warned when linked at the other.

**Fix:** set both app configurations to `min_ios_version_supported`, and keep
them in step on every RN bump. Health check — the count, since the failure is
driven by volume:

```bash
grep -c "ld: warning" <archive>.log
```

One is expected (`ignoring duplicate libraries: '-lc++'`, because the pods
xcconfig and the target both pass it, exactly as upstream's template does).
Thousands means the deployment targets have drifted apart again.

This reproduces on **some Xcodes only** — 26.5 on the build machines failed on it
twice while 26.6 locally linked the identical warnings and archived fine. **A
green local archive does not clear it.**

Reach for `xcresulttool` whenever the text log looks entirely green. It is also
the fastest way to read *any* archive failure: it lists `errorCount` and every
issue as JSON instead of leaving you to grep eight megabytes.

## `The iOS deployment target 'IPHONEOS_DEPLOYMENT_TARGET' is set to 9.0, but the range of supported deployment target versions is 15.0 to 27.0.x`

```
RNSVG-RNSVGFilters
The iOS deployment target 'IPHONEOS_DEPLOYMENT_TARGET' is set to 12.4, but the
range of supported deployment target versions is 15.0 to 27.0.x.
```

**Read the target names.** They are not the pods. They are the resource bundle
targets of the pods: `<Pod>-<Pod>PrivacyInfo`, `RNSVG-RNSVGFilters`,
`Sentry-Sentry`, `RNCAsyncStorage-RNCAsyncStorage_resources`. The value in each
message comes from that pod's podspec, which is often 9.0 or 12.4.

Xcode 27 supports deployment targets from 15.0 only, and a lower value is an
**error**. Xcode 26 gave the same message as a warning. The failure starts when
the build image moves to Xcode 27, with no change in the repo.

`react_native_post_install` does not fix it. Its `updateOSDeploymentTarget`
(`react-native/scripts/cocoapods/utils.rb`, RN 0.85) raises only
`target_installation_result.native_target`, the main target of each pod. The
resource bundle targets keep the podspec value.

**Fix:** in the `Podfile` `post_install`, after `react_native_post_install`,
raise every configuration of every target in `installer.pods_project`:

```ruby
installer.pods_project.targets.each do |target|
  target.build_configurations.each do |config|
    # Xcode 27 rejects deployment targets below 15.0. React Native raises only
    # the main pod targets, so raise resource bundle targets here too.
    version = config.build_settings['IPHONEOS_DEPLOYMENT_TARGET']
    if version.nil? ||
       Gem::Version.new(version) < Gem::Version.new(min_ios_version_supported)
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = min_ios_version_supported
    end
  end
end
```

Check after a local `pod install`. Expect one line only, the value of
`min_ios_version_supported`:

```bash
grep -o "IPHONEOS_DEPLOYMENT_TARGET = [^;]*" ios/Pods/Pods.xcodeproj/project.pbxproj \
  | sort | uniq -c
```

A local Xcode 26 archive does not show the error, so **a green local archive
does not clear it**. Only the next cloud build does.

_Seen 25.09.2026 · RN 0.85.3 · fixed in the Lumee `Podfile`, cloud build green._

**The app target can fail the same way.** A project created from an old
template can still have `IPHONEOS_DEPLOYMENT_TARGET = 12.4` on the app target
(the message then names `from project '<App>'`, not `'Pods'`). The Podfile fix
does not touch it. Set it to `min_ios_version_supported` in both app
configurations of `project.pbxproj` — Phase 2 of the skill.

_Seen 16.10.2026 · Xcode 27.1 · RN 0.88.0 · app target at 12.4._

## `extra argument 'connectionOptions' in call` after a React Native upgrade

```
SceneDelegate.swift: error: extra argument 'connectionOptions' in call
SceneDelegate.swift: error: type 'RCTLinkingManager' has no member 'scene'
```

Any Swift error on an API that the **new** RN version adds has the same cause:
the build compiles against the **old** prebuilt core. `Podfile.lock` pins
`React-Core-prebuilt` and `ReactNativeDependencies` by version, and
`pod install` after the `package.json` bump can keep the old ones. Check:

```sh
grep -E '  - (React-Core-prebuilt|ReactNativeDependencies) \(' ios/Podfile.lock
```

**Fix**, then commit the new `Podfile.lock`:

```sh
cd ios && bundle exec pod update React-Core-prebuilt ReactNativeDependencies --no-repo-update
```

If the old lockfile reaches the cloud, the archive fails with the same errors.
The `upgrade-react-native` skill has the full upgrade procedure.

_Seen 16.10.2026 · RN 0.87.0 → 0.88.0 · local build._

## `ld: library 'd64' not found` / `-ld64` / `-ld_classic` deprecation warnings

```
ld: library 'd64' not found
clang: error: linker command failed with exit code 1 (use -v to see invocation)
```

**On Xcode 27 this is a hard link error.** The Xcode 27 driver no longer
treats `-ld64` as a linker selection. It reads it as `-l d64`, "link the
library `d64`", and the app target fails to link. Look for `-ld64` in the
link command, between `-lc++` and `-Xlinker -alias`. Remove the entry from both
`OTHER_LDFLAGS` blocks of the app target in `project.pbxproj`.

_Seen 16.10.2026 · Xcode 27.1 · RN 0.88.0 · local simulator build._

On older Xcodes, `-ld64` in `OTHER_LDFLAGS` selects the classic linker and
draws `ld: warning: -ld_classic is deprecated and will be removed in a future
release` — a contributor to the volume problem above.

It was never yours and is no longer React Native's. Xcode 15 shipped a new
linker (`ld_prime`) that broke a lot of projects, so the RN 0.72-era template
pushed `-ld_classic` — spelled `-ld64` during the Xcode 15 betas — into
`OTHER_LDFLAGS`. Upstream has dropped it; the current template ships plain
`"$(inherited)", "-ObjC", "-lc++"`. It survives in older projects only because it
was copied in at init and never revisited.

**Do not add it back to silence a linker problem.** Apple has said it will be
removed outright, and on a modern Xcode it buys nothing.

## Archive is green, TestFlight is empty

A green Archive **does not upload anything**. In order:

1. Workflow → **Archive** action → *Deployment Preparation* must be
   **"App Store Connect and TestFlight"**. Set to `Development` or `Testing`, the
   archive is only a downloadable artifact.
2. Add **Post-Action → TestFlight Internal Testing** and pick a tester group.
3. The app record for the bundle id must already exist in App Store Connect.
   Xcode Cloud will not create it.
4. If the upload succeeded but the build never appears, Apple emails the reason.
5. Processing is normally 5–15 minutes. Longer than an hour with no email means
   it was never uploaded.

Fast check: open the finished build and look at its artifacts. An `.xcarchive`
with no `.ipa` means nothing was sent.

## The first archive after switching to TestFlight fails

Expect this. Under `Development` the archive signs ad-hoc and never checks
entitlements; under TestFlight it signs for **distribution**, and everything the
app claims has to exist on the account behind the signing team. `xcodebuild`
reports that as a bare exit code 65 — the reason is in the `error:` lines further
down, not in the exit code. (If there is no `error:` line at all, see the exit-65
entry above; it is a different animal.)

For each capability the app and its extensions claim, four things must exist —
using App Groups as the worked example:

| What | Where |
| --- | --- |
| The app group itself | Identifiers → App Groups |
| The app's App ID assigned to it | Identifiers → App IDs → App Groups |
| Each extension's App ID assigned to it | same — the extension needs it too |
| An app record for the bundle id | App Store Connect |

**Enabling a capability is not the same as assigning the App ID to the group.** A
profile built from a capability with no group assigned still fails. Xcode Cloud
only consumes profiles, it never creates capabilities — opening the workspace in
Xcode once with automatic signing does create them, which is why that is the
quick repair.

## Build rejected for a duplicate build number

App Store Connect rejects any build reusing a `CFBundleVersion` under the same
marketing version. The RN template hardcodes `CURRENT_PROJECT_VERSION = 1` in
every configuration, which survives exactly one upload. Stamp `$CI_BUILD_NUMBER`
over all of them in `ci_pre_xcodebuild.sh`.

**That stamp does not reach TestFlight, and on an app that already shipped it is
not the number that matters.** Two separate facts, and the second one bites:

Xcode Cloud's counter is per product, starts at 1, counts failed builds, and
knows nothing about anything uploaded before it existed — Xcode, Transporter,
Fastlane. An app already on build 8 gets a cloud build numbered 1, and TestFlight
refuses it: build numbers must *increase* within a marketing version, not merely
be unique.

The instinct is to fix that in the repo — a constant offset, a computed number, a
commit count stamped into `project.pbxproj`. **None of it works for a build
distributed to App Store Connect.** Xcode Cloud writes its own
`exportOptions.plist` using `CI_BUILD_NUMBER` and rewrites the build number at
export, so whatever the script wrote is overwritten on the way out. The archive
goes green, TestFlight shows the cloud counter, and the workaround looks like it
silently did nothing — because it did.

The only place to change it is **App Store Connect → Xcode Cloud → Settings →
Build Number**, which sets the *next* build number and auto-increments from
there. Set it once, past the highest build already uploaded by hand. There is no
documented way to make Xcode Cloud read `CFBundleVersion` instead
([forums/683890](https://developer.apple.com/forums/thread/683890)).

Keep stamping `$CI_BUILD_NUMBER` in `ci_pre_xcodebuild.sh` anyway: it is what
keeps a *local* or manual archive off the template's hardcoded `1`. Just do not
expect it to control TestFlight, and do not build repo-side logic on top of it.

## "Preparing build for App Store Connect failed", and no log has an error

The archive is green. All three exports (`app-store`, `ad-hoc`, `development`)
end in `** EXPORT SUCCEEDED **`. Then the last step, **Prepare Build for App
Store Connect**, fails with that one line and no other text. The downloaded
logs bundle has no `error:` line anywhere, because it stops at the export. The
upload and Apple's check of the build come after the export, so their log is not
in the bundle.

**The usual cause is a closed version.** When a version is released on the App
Store, App Store Connect closes that `MARKETING_VERSION` to new builds. The RN
template sets `1.0`, so the first push after the first release fails this way.
The build number cannot help: a closed version refuses every build number.

The misleading parts:

- The export logs make the signing look good, and the signing *is* good. Do not
  debug profiles or the App Group.
- `IDEDistribution.critical.log` shows `Unable to authenticate with App Store
  Connect` and `Failed to find an account with App Store Connect access`. Both
  lines are in a successful export too. They are not the cause.
- The build number is stamped correctly. The build number is not the cause.

Apple sends the real reason only by email to the account holder ("There's an
issue with your build", `ITMS-9xxxx`, "train version '1.0' is closed"). Read
that email before you form a theory. If it is not available, ask whether the
current marketing version is already live.

Fix: set `MARKETING_VERSION` to the next version in every configuration of every
target (the app and each extension), then push. Change it again each time a
version goes live, before the next push to the release branch. Observed on RN
0.86, Xcode 27, 2026-09-28: `1.0` refused, `1.0.1` reached TestFlight.

## Every build lands in "Missing Compliance"

Declare `ITSAppUsesNonExemptEncryption` in the app's `Info.plist`. Without it,
each build sits in "Missing Compliance" and cannot reach testers until the
question is answered by hand, one build at a time. `false` is correct for an app
using only standard HTTPS, which is exempt — revisit if it ever ships its own
cryptography.

## A green archive ships with an API key silently empty (react-native-config)

Nothing errors. The archive is green, TestFlight gets the build, and whatever
the app does with the missing key just quietly doesn't work — a blank feed, a
login that never succeeds, a fetch that always fails. Grep the build log for
`Missing .env file` to confirm this is it.

`react-native-config` does not read the process environment. Its CocoaPods
script phase (`BuildDotenvConfig.rb`, wired in by the pod's own `script_phase`,
not by anything hand-added to `project.pbxproj`) reads a literal `.env` file
from the repo root at build time, and a missing file is a **warning, not a
failure** — it falls back to an empty config and the build proceeds. `.env` is
gitignored in essentially every RN project, so Xcode Cloud's clone never has
one, and setting the key as a Shared Environment Variable on the workflow does
not fix it — that only makes the value visible to the `ci_scripts` shells, not
to the pod's script phase.

The fix is to have `ci_post_clone.sh` write the file the pod actually reads,
from the value Xcode Cloud actually gave it:

```sh
: "${MY_API_KEY:?MY_API_KEY is not set — add it as a Shared Environment Variable on the Xcode Cloud workflow}"
printf 'MY_API_KEY=%s\n' "$MY_API_KEY" > "$REPO_ROOT/.env"
```

Do this before anything else runs in the script, and let `:?` abort the build
loudly if the variable is unset — the whole failure mode here is that a missing
value is silent by default at three different layers (Xcode Cloud, the script
phase, the app's own fallback-to-empty-string reads), so the one layer under
this repo's control should not add a fourth.

## `dyld: Library not loaded: …/libsimdjson.NN.dylib` from `node --version`

```
dyld[4217]: Library not loaded: /opt/homebrew/opt/simdjson/lib/libsimdjson.39.dylib
  Referenced from: … /opt/homebrew/Cellar/node@22/22.24.0/bin/node
ci_post_clone.sh: line 78:  4217 Abort trap: 6           node --version
```

Every bottle installed cleanly, and the crash bundle holds only a `node` crash
report, so it reads as a node bug. It is a Homebrew version mismatch. Homebrew's
node links to about a dozen other formulae by exact library version, and the
runner's formula list is a snapshot. Here it had `simdjson` 5.5.0 with a `node@22`
built for the version before it. Homebrew released the matching rebuild about a
day later (21 to 22 December 2026).

**A retry does not help**: the same image gives the same broken pair. The library
name will differ next time, so match on `Library not loaded` and `node`.

Install the official nodejs.org tarball instead, pinned and checked by SHA-256, as
the template does. It links to nothing outside macOS, and up to node 24 it brings
corepack too.
