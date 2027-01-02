# Changelog

## Unreleased

## 0.7.0 - 2027-01-02

- Added a full-screen A/B viewer for comparing each encoder against the original.
- Expanded the encoding recommendation with the worst sampled VMAF score, estimated size, source reduction, and time.

## 0.6.0 - 2026-12-31

- Added per-scene VMAF scores and a recommendation for the smallest estimated encode that saves space and meets the quality target in every sampled scene.

## 0.5.0 - 2026-12-31

- Added encoding comparisons for the same source segment, with an original reference, Apple HEVC and x265 variants, and sample-based size estimates.

## 0.4.0 - 2026-12-31

- Added per-file Apple HEVC bitrate recommendations based on a target output size, with a preview and explicit application.

## 0.3.1 - 2026-12-30

- Bundled the project license and third-party notices with the app.
- Added isolated installer checks, pinned source collection and SHA-256 checksums for local and manual GitHub Actions release preparation.

## 0.3.0 - 2026-12-30

- Added persistent batch reports, file comparisons, monthly and lifetime totals, and encoder performance summaries.
- Added HTML, PDF, CSV and JSON exports, optional full-video quality measurements and finer Apple HEVC bitrate control.
- Kept test clips separate from savings and historical totals. Report save errors prevent automatic sleep.

## 0.2.1 - 2026-12-30

- Fixed update checks and release links to use the syluccy/muxora GitHub repository.

## 0.2.0 - 2026-12-30

- Enabled live idle sleep prevention, notifications and end-of-queue sleep settings while running or paused.
- Added a dynamic estimate of remaining processing time.
- Added Light, Medium, High and Custom x265 CPU load controls.
- Added Apple HEVC preferences for power efficiency, automatic operation and speed.

## 0.1.0 - 2026-12-30

- Introduced the native macOS workspace, media inspection, track rules and batch processing.
- Added encode, remux and MKV quick edit workflows with per-file previews.
- Added persistent queue and history, JSON profiles, opt-in power controls and release checks.
- Added local Apple Silicon app and installer builds.
