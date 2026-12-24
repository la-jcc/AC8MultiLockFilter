# Changelog

## 0.12.7 - 2026-12-24

- Added support for the 2026.12.24 game update on Steam (build 27524536). Earlier supported builds still work.

## 0.12.6 - 2026-12-15

- Added support for the 2026.12.15 game update on Steam (build 27079173).

## 0.12.5 - 2026-12-02

- Fixed a case where some multi-lock seekers stayed empty after excluded wing locks were cleared and new targets entered range later.
- Each cleared seeker can acquire one replacement. Set `seeker_search_seconds` to adjust its search window (default 6 seconds, range 1–30).

## 0.12.2 - 2026-12-01

- Refresh target data each game update so a newly spawned aircraft cannot inherit details from an aircraft that used the same address.
- Keep explicitly excluded categories, including bomber wings by default, out of multi-lock even when the main body is unavailable.
- Skip unnecessary seeker work and verify clears before reporting success.

## 0.12.1 - 2026-12-01

- Added support for ACE COMBAT 8 Ver.1.02.000 on Steam (build 26581806).
- Restores the part multi-lock filter and one-lock-per-target mode on this build.

## 0.12.0 - 2026-11-29

First public release.

- XAAM and other multi-lock weapons lock only the bomber's fuselage, not its wings.
- No duplicate locks with the 8AGM: one missile per target.
