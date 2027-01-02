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

For Apple HEVC, select **Suggest bitrate…** and enter a target size reduction to preview the recommended video bitrate for the selected file. Muxora estimates a video budget for each file using its duration and the space needed for other tracks and container overhead. Select **Apply to batch** to calculate each file’s target separately. Choose **Use manual bitrate** to restore the manual target. The final size and visual quality can vary. Use a sample encode to judge quality before starting the batch.

The estimated time remaining updates during processing as the measured speed changes. For example, `ETA 1d 03h 20m 15s` means 1 day, 3 hours, 20 minutes and 15 seconds remaining.

## Compare encoding options

In **Encode** mode, select a file in the idle queue and click **Compare encoding options…**. Sample scenes across the file or enter a start time for a specific scene. The original and encoded previews use the same source positions. Choose **Open full-screen A/B** on an encoder to compare it with the original in the selected scene. Use the 1:1 view to inspect detail at one image pixel per physical display pixel. Playback uses video-only previews, including high-quality proxies for compatibility. If playback is unavailable, compare the matching still frames.

In the full-screen viewer, press **A** or **1** for the original, **B** or **2** for the encode, **Space** to play or pause, **P** to toggle 1:1 pixels, and **Esc** to close.

Set **Quality goal (VMAF)** and choose **Find smallest qualifying encode** to test additional settings. The recommendation considers encodes that meet the goal on every sampled scene and are estimated to be smaller than both the source file and the projected video-copy output. The summary shows the worst sampled score, estimated size, reduction against the source, and processing time. Estimates depend on how well the sampled scenes represent the rest of the file.

## Prepare a release

From a Git checkout on Apple Silicon, run `scripts/release.sh`. It reads the version from `Resources/Info.plist`, runs the packaging tests, rebuilds the installer in a private workspace under `.build/`, and runs the Swift tests against the bundled helpers. It expands the package without installing it, checks the payload, metadata, signatures, arm64 deployment targets and linked libraries, and collects pinned third-party sources. Downloads are cached under `.build/vendor/` and `.build/sources/`. Run only one preparation at a time.

A successful run produces four files under `dist/release/0.7.0/` for this version.

- `Muxora-0.7.0-arm64.pkg`
- `Muxora-ThirdParty-Sources.tar.gz`
- `THIRD_PARTY_NOTICES.md`
- `SHA256SUMS.txt`

The existing app stays untouched. A successful rebuild moves the previous same-version output to `.build/previous.*/`. A failed build may leave an earlier release in place. Check the exit status before using any files. Dirty checkouts produce preview builds only.

On GitHub, select **Actions → Prepare release → Run workflow** and choose the reviewed ref. The manual workflow has read-only repository access and stores the files as a single Actions artifact. It does not create tags, create releases or publish assets.

## Distribution checks

The app uses ad hoc signatures. The installer is unsigned and the distribution is not notarized. Gatekeeper may block installation or launch. Never disable system protections to pass these checks.

1. On a clean Apple Silicon Mac running macOS 15 without Homebrew or media tools, download all four files together. Run `shasum -a 256 -c SHA256SUMS.txt` in their directory. Confirm the hashes against a trusted copy.
2. Open the installer normally, record any Gatekeeper warnings or blocks, and check that Muxora appears in Applications. Launch it, confirm the version and inspect a sample video.
3. Test Encode and Remux, then Quick Edit on a disposable MKV copy. Reopen the outputs and check playback, tracks and metadata. Repeat on the latest supported macOS. Record any blocked step as unverified.

The MIT license covers original Muxora code only. Review [third-party notices](THIRD_PARTY_NOTICES.md), [pinned inputs](scripts/vendor-lock.json), embedded licenses and the source archive before distribution. Verify source correspondence, patches, build instructions and any relinking requirements for the actual binaries, including upstream prebuilt components. Checksums alone cannot establish license compliance. Resolve gaps before publication and keep required source available with the binaries.

## Upload separately

Only after explicit publication approval, use a clean checkout of the existing remote tag and prepare the package again locally. An existing published GitHub release for that tag and an authenticated GitHub CLI with write access are required. For this version, run the following separate command after the checks above.

```sh
python3 scripts/upload_release.py --approved-tag v0.7.0
```

The uploader checks the version, remote tag commit, local preparation receipt, exact filenames and checksums. It refuses existing asset names. It cannot upload a downloaded Actions artifact alone. If an upload fails, inspect the release for partial uploads before taking further action.
