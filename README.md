# iPhone Activity Archive

A small native macOS app for keeping a long-running history of **one iPhone’s foreground app use**. It reads the activity records already present on your Mac, stores the original event bytes in SQLite, and produces daily totals in a CSV that opens in Numbers or Excel.

[中文独立使用说明](docs/guide.zh-CN.md) · [Storage and queries](#storage-and-queries) · [Troubleshooting](#troubleshooting)

> This is an independent tool. Apple’s local storage format is undocumented. A Mac can have incomplete, delayed, or no phone records. The calculated time can differ from the Screen Time report on the phone.

## What runs on your Mac

1. The app identifies remote iPhone records using the Mac’s Biome and Knowledge device metadata. On first import it needs exactly one eligible iPhone. It saves that peer locally and refuses to silently switch phones.
2. Each run scans the available segments for that peer. It preserves live, checksum-valid records, deduplicates repeated imports and picks up delayed events. The raw archive has no automatic expiry.
3. The app pairs foreground transitions by app, excludes system overlays from totals, splits intervals at Pacific midnight and counts overlapping time once. It keeps unmatched events so later imports can complete them.
4. A per-user macOS LaunchAgent runs at login and at minute 17 of each hour. It exits after each run. No open window, server, Python runtime, API key or AI subscription is required.

The app reads files already on the Mac. It cannot force an iPhone to sync, change Screen Time settings, or recover records removed before the first import. It makes no network requests.

## Build and install

Use macOS 15 or later with Apple’s Command Line Tools or Xcode. The project uses Swift, AppKit, Foundation, SQLite and zlib from the Apple SDK. The build is local and ad hoc signed. It has no external package dependencies. The code has been built and tested with synthetic data on macOS 15. Compatibility with other releases depends on Apple’s data formats.

```sh
./test.sh
./build.sh
open .build
```

The tests generate temporary, synthetic SEGB segments and mock device databases under `.build`. The test build excludes the user interface and login job installer. It does not need Full Disk Access.

1. Move **iPhone Activity Archive.app** from `.build` to **~/Applications** before opening it. Keep the app there. Avoid installing over an existing archive or running two copies against one database.
2. Review the source before granting **System Settings → Privacy & Security → Full Disk Access** to the installed app. This is a broad macOS permission. Only the app needs it for the protected Apple stores. Relaunch after granting access.
3. Open the app in Finder. The first successful import registers the hourly job for the current macOS account. Check **System Settings → General → Login Items & Extensions** if macOS requests approval.
4. Click **Show Archive**. Review `status.txt`, `schedule.txt` and `daily.csv`. Compare a few completed days with the report for the same iPhone. You can close the window.

### More than one iPhone

The app does not guess which device to use. Before the first successful import, you can put one hardware model identifier in `preferred-model.txt` in the archive folder. Use a model identifier of the form `iPhone<number>,<number>`. Device names, serial numbers and Apple account email addresses do not belong there. If multiple devices still match, the app stops. Changing this file after pairing does not retarget an archive. Preserve the original archive when changing phones.

## Storage and queries

Open **Show Archive** or go to `~/Library/Application Support/iPhoneActivityArchive/` in Finder.

| File | Contents |
| --- | --- |
| `archive.sqlite` | Primary archive, derived sessions, daily totals, one device binding and import log |
| `daily.csv` | Rebuilt on successful imports. Times are in America/Los_Angeles, with daylight saving transitions |
| `backup.sqlite` | One rolling, locally verified snapshot refreshed on the first successful run of a new Pacific day |
| `status.txt` | Latest check time, newest event, counters and any failure or stale-data warning |
| `schedule.txt` | Result of scheduling on a successful manual launch |

**Privacy.** The database, its snapshot and the CSV are personal data. They live outside the repository. The database contains device identifiers, timestamps, bundle identifiers and original binary payloads. Files use your local user’s permissions. There is no additional application-level encryption. Keep backups private. Never attach the archive, segment files, device IDs, app lists or unredacted logs to a public issue.

### Read daily totals

```sh
db="$HOME/Library/Application Support/iPhoneActivityArchive/archive.sqlite"
sqlite3 -readonly -header -column "$db" '
  SELECT day, round(foreground_s / 60.0, 1) AS minutes, starts, unmatched
  FROM daily ORDER BY day DESC LIMIT 14;'
```

For incomplete days or missing dates, also inspect `daily.csv` and the latest source timestamp in `status.txt`. An empty day is not evidence of zero use.

### Data model

| Table or view | Interpretation |
| --- | --- |
| `phone` | A single pinned peer and hardware model. Keep this row private. |
| `raw_events` | Live records including headers, payload, trailer, checksum, source position and timestamps. Duplicate key is stream, segment, byte offset and CRC32. |
| `app_events` | Distinct decoded `App.InFocus` transitions of kind 1. The app preserves other kinds but excludes them from the daily total. |
| `sessions` | Matched start/end times and app bundle IDs. Intervals must be positive and at most 24 hours. |
| `daily` | Union duration in seconds, sum before deduplication, removed overlap, session starts and unmatched event counts. |
| `runs` | Committed imports and counters. A run can add zero rows. Check the status file for later errors. |

Fields ending in `_cf` use seconds since 2001-01-01 00:00:00 UTC. Add 978307200 to convert to Unix seconds. Use `time_cf` for the event, `recorded_cf` for the segment index timestamp, and `saved_cf` for the import time. Only `App.InFocus` is decoded for totals. The app also checks for a small set of optional Screen Time streams. Their presence and contents vary. The archive does not promise access to every metric in Settings.

## Troubleshooting

- **No data.** Check the Full Disk Access entry for the installed build and that the phone’s activity reaches the Mac. The tool does not change Share Across Devices. Turning that on can affect limits and combined reports.
- **Stale time.** A check can succeed without new records. Compare the last event with the last run. After 36 hours without a fresh event, the app writes a warning in its status file. This is a local warning, not a notification service.
- **Sleep and shutdown.** Calendar launches missed during sleep are coalesced at wake. When the Mac is off, the program cannot run. At login it rescans what remains. Long gaps can outlast the records available from Apple.
- **Rebuilding or moving.** A new ad hoc signature may require you to grant access again. The job remembers an absolute application path. If it differs, the app leaves the existing job intact. Restore the previous app path or unregister the old job before launching the replacement.

Check the public build’s job from a logged-in Terminal session.

```sh
job=local.iPhoneActivityArchive.hourly
launchctl print "gui/$(id -u)/$job"
```

Between runs, `state = not running` is normal. Look at the last exit code and the status file. To stop future imports, close the app, unload its job and move the job definition out of LaunchAgents. These commands leave the archive in place.

```sh
job=local.iPhoneActivityArchive.hourly
launchctl bootout "gui/$(id -u)/$job"
mv -n "$HOME/Library/LaunchAgents/$job.plist" "$HOME/Library/Application Support/iPhoneActivityArchive/$job.plist.disabled"
```

Opening the app manually can register it again. To uninstall, remove the app and its Full Disk Access entry after stopping the job. Keep a separate backup before modifying the archive. The rotating snapshot cannot protect against loss of the Mac.

## Implementation references

- [Apple’s launchd scheduling guide](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/ScheduledJobs.html)
- [Screen Time Archive](https://github.com/tobias-x/screentime-archive) for SEGB parsing and session concepts
- [Screen Time Exporter](https://github.com/nichtlegacy/screentime) for device metadata cross-references
- [Third-party notices](THIRD_PARTY_NOTICES.md)
