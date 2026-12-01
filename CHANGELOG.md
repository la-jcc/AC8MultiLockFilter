# Changelog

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
