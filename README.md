# Muxora

Native SwiftUI batch video processing for Apple Silicon Macs running macOS 15 or newer.

## Local development

Use macOS with Swift, the Apple command-line tools, Python 3 and curl. Run from this directory.

```sh
scripts/test.sh
scripts/build.sh
scripts/package.sh
```

The tests exercise the media engine. Building creates the app shell. Packaging builds again, verifies pinned third-party archives, bundles the required tools and creates a local installer in `dist/`. Use the packaged `dist/Muxora.app` for processing. The bare build may lack helpers. Build inputs and caches stay under `.build/`.

## Processing

1. Add media or drop files and folders. Folder scans exclude hidden files, package contents and output subfolders. Rescan after changing scan options.
2. Inspect stream details, pick **Encode**, **Remux** or **Quick Edit**, and configure track rules. The default copies existing HEVC video. The **Original x265 • Opus** profile skips HEVC files entirely.
3. Review the plan for each file. Test a sample before a large encode. The disk check estimates space from source size. Actual output can be larger.
4. Start the serial queue. Pause, cancel or retry as needed. A restored queue waits for manual start. Interrupted files restart from the beginning.

Encode and Remux produce MKV files. Existing targets are skipped or numbered. **Quick Edit changes original MKV files** after confirmation. Keep backups enabled and retain an independent copy. Do not disconnect storage during processing. Sleep is opt-in and has a cancellable countdown. Check the automation settings before starting a batch.

Session data, including paths, stream metadata, settings, saved profiles and recent history, lives in `~/Library/Application Support/Muxora/session.json`. Imported JSON profiles enable backups and disable sleep actions. Update checks contact GitHub Releases and do not install updates.

## Reports

Batch reports are enabled by default. Open Reports to review results and export HTML, PDF, CSV or JSON. For automatic exports, choose a format before starting. Exports go to the Reports/Exports subfolder unless you select another folder. Report files include local paths and media metadata. Review them before sharing. A report save or export failure prevents automatic sleep.

Muxora stores one JSON file per batch in `~/Library/Application Support/Muxora/Reports/`. Back up this folder alongside the session file. Clearing recent job history does not delete reports. Lifetime and calendar-month totals use the stored reports, independent of the 500-job history limit. Months use the completion date in local time. Earlier jobs without reports are not reconstructed.

Savings compare completed files with both input and output sizes available. Negative savings indicate growth. Totals exclude backups, temporary files and filesystem overhead. Quick Edit compares the original and replacement sizes. Test clips have separate reports and do not count toward savings or historical totals. Active time excludes pauses. Processing speed compares media duration with active processing time.

Optional quality analysis compares decoded video against the source and adds processing time, CPU use and disk reads. VMAF, SSIM and PSNR depend on filter support and compatible streams. Missing measurements are unavailable, not a score of zero.

## Live automation

While the queue runs or is paused, changing idle sleep prevention takes effect immediately. Notification and sleep preferences, including the countdown duration, use their latest values when processing finishes. Turning off sleep cancels a pending countdown. Sleep requires at least one successful job, a complete scan and no failures or cancellations. Test clips never trigger sleep.

The display sleep option is captured at queue start and applies once, at the first runnable job. Changes during processing apply to the next queue. Media settings stay fixed throughout the run.

## Encoding load and timing

Open **Encoding > Video** and adjust the settings before starting the queue.

- **x265 CPU load** — Light requests 2 worker pool threads, Medium 4 and High 6. Enter another value in Threads to switch to Custom. These are scheduling hints. Total CPU usage can vary.
- **Apple HEVC hardware preference** — Light favors power efficiency, Medium selects automatic behavior and High favors speed. These hints depend on hardware support.
- **Copy** — Video passes through without a video encoder. Neither load setting applies.

The estimated time remaining updates during processing as the measured speed changes. For example, `ETA 1d 03h 20m 15s` means 1 day, 3 hours, 20 minutes and 15 seconds remaining.

## Distribution

This local package uses ad hoc app signing. It is not signed with Developer ID or notarized. Gatekeeper may block downloads from GitHub. Before publishing an unsigned GitHub release, review each bundled component's license, provide the required notices and corresponding source, and verify compatibility on clean Macs. Developer ID signing, notarization and stapling are optional future distribution improvements. The MIT license covers original Muxora source only. See `scripts/vendor-lock.json` for pinned third-party inputs.
