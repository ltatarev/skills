---
name: slim-simulators
description: >
  Free disk space taken by iOS simulators without losing the simulators, their
  apps or app data. Deletes wallpaper snapshots, system logs and Siri voice temp
  files, which iOS rebuilds. Use when the user says "simulators take too much
  space", "slim down the simulators", "CoreSimulator is huge", "my disk is full"
  on a Mac used for iOS work, or "do I need all these runtimes"; when a build or
  a simulator boot fails with "No space left on device"; or before deleting
  anything under ~/Library/Developer/CoreSimulator.
---

# Slim Simulators

A simulator that has been used for a week or two can hold several GB that no app
needs. Most of it is pre-rendered wallpaper, which iOS keeps adding to.

## What is in a simulator

Paths are under `~/Library/Developer/CoreSimulator/Devices/<UDID>/data`. Sizes
are from two simulators on iOS 27.2, 11 and 13 days old.

| What | Path | Size | Delete? |
| --- | --- | --- | --- |
| Wallpaper snapshots | `Library/Application Support/PRBPosterExtensionDataStore` | 2.5–4.4 GB | Yes, the snapshots only |
| System logs | `var/db/diagnostics` | 0.7 GB | Yes, unless someone is debugging with them |
| Siri voice temp files | `tmp/com.apple.sirittsd` | 0.3 GB | Yes; a shutdown may clear them already |
| Apple downloads (Siri, language) | `private/var/MobileAsset` | 2 GB | No, iOS manages them and may download them again |
| Apps and their data | `Containers` | varies | No, only by uninstalling an app the user names |

## Procedure

1. **Measure.** Note the free space, then list the simulators and their sizes:

   ```bash
   df -h /System/Volumes/Data
   xcrun simctl list devices
   du -sh ~/Library/Developer/CoreSimulator/Devices/*
   ```

2. **Dry run.** `references/slim-simulator.sh` is in this skill's directory. With
   only a UDID it lists what would go and changes nothing, so it is safe on a
   booted simulator:

   ```bash
   <skill-dir>/references/slim-simulator.sh <UDID>
   ```

3. **Ask.** Show the sizes. Say that the simulators must be shut down, which
   closes what runs in them. If the repo or the user has a way to claim
   simulators, check that no other session uses them.
4. **Clean one simulator first:**

   ```bash
   xcrun simctl shutdown <UDID>
   <skill-dir>/references/slim-simulator.sh <UDID> --apply
   ```

5. **Check it before you do the next one.** Boot it, look at the Home Screen and
   open one of the user's apps:

   ```bash
   xcrun simctl boot <UDID> && xcrun simctl bootstatus <UDID>
   xcrun simctl listapps <UDID>
   ```

6. **Clean the others**, check each the same way, and leave every simulator in
   the state the user asked for.
7. **Report** the size before and after for each simulator, and the free space.
   Say that the snapshots grow back with use.

## If that is not enough

Report these and let the user choose. Do not delete them as part of a cleanup.

- **Simulators nobody uses.** `xcrun simctl delete unavailable` removes only
  those whose runtime is gone. Deleting any other one loses its apps and data.
- **Runtimes** (`xcrun simctl runtime list`), often 7–8 GB each. Two with the
  same iOS version are not always duplicates: iPhone Duo has its own. Before you
  call one unused, read the runtime of every simulator:

  ```bash
  plutil -extract runtime raw ~/Library/Developer/CoreSimulator/Devices/<UDID>/device.plist
  ```

- **`~/Library/Developer/Xcode/DerivedData`** and **`iOS DeviceSupport`**. Xcode
  rebuilds both; the first build or the next device connection is slower.

## Danger zone

- **Never delete from a booted simulator.** The script refuses to.
- **Never delete `PRBPosterExtensionDataStore` itself.** It also holds the
  wallpaper settings.
- **Delete each `SnapshotCache.cachedb` as a whole.** It has a database that
  indexes the images; removing only the `.atx` files leaves the two out of step.
- **Do not use `simctl erase` to save space** unless the user agrees to lose
  every app, login and setting in that simulator.
- **Blank Home Screen icons just after boot are normal.** Wait a minute and look
  again before you call it a fault.
- **Shut each simulator down again before you boot the next one.** The first
  boot after a cleanup redraws wallpapers and is heavy. With two at once,
  `simctl spawn` and app launches can time out; that is load, not damage. Check
  `uptime` and try again when it settles.
- **A React Native red screen may not be from the cleanup.** "React Native
  version mismatch" can mean that Metro is serving another project. Check the
  folder it runs in: `lsof -a -p $(lsof -tiTCP:8081 -sTCP:LISTEN) -d cwd`.

## Definition of done

- [ ] The user saw the dry-run sizes and agreed to the shutdown and the delete.
- [ ] Every cleaned simulator booted, and its apps are still installed.
- [ ] No simulator, runtime or app was deleted without a separate yes.
- [ ] The report gives sizes before and after, and the free disk space.
