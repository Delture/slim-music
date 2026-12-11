---
name: verify-invariants
description: Re-run slim-music's formal verification suite (Z3 SMT proofs, TLA+/TLC statecharts via /statechart, Rust proptest, and Vitest fast-check + structural invariants) whenever touching playback state, audio caching, session persistence, LRC/artist parsing, or local playlists.
---

# verify-invariants (slim-music)

Re-runs every formal proof, finite-state model check, and historical-bug property test covering slim-music's implicit invariants.

## One-command run

```bash
bash verify/run.sh
```

To inspect rendered Mermaid statecharts for the TLA+ models, invoke `/statechart` on any spec in `verify/tla/` with its matching `.view.mjs` file:

```bash
~/.gemini/config/plugins/pstack/skills/statechart/scripts/statechart verify/tla/AudioCacheFixed.tla --view verify/tla/AudioCacheFixed.view.mjs
~/.gemini/config/plugins/pstack/skills/statechart/scripts/statechart verify/tla/PlaybackFixed.tla --view verify/tla/PlaybackFixed.view.mjs
~/.gemini/config/plugins/pstack/skills/statechart/scripts/statechart verify/tla/SessionLikeAndLogoutFixed.tla --view verify/tla/SessionLikeAndLogoutFixed.view.mjs
```

To reproduce the original pre-fix Z3 counterexamples for educational/regression reference:

```bash
uv run --with z3-solver python3 verify/prove_invariants.py --mode current
```

## Covered files, functions, and invariants

| Layer | Production files & functions | Verification artifact | Key invariants checked |
|---|---|---|---|
| Audio Cache concurrency & quality fallback | `src-tauri/src/cache.rs` (`download_audio`, `clear`, `audio_cached_path`, `validate_or_remove_indexed`, `enforce_audio_limit_except`) | `verify/tla/AudioCacheFixed.tla`, `src-tauri/src/prop_tests.rs` | `NoResurrectionAfterClear` (`commit_lock` epoch fence), `ValidHigherQualityFound` (corrupt higher quality falls through to next valid quality), quality monotonicity (`stored >= requested`), signed URL excluded via `without_url()` |
| Playback queue & auto-skip state machine | `src/lib/player.ts` (`playList`, `loadCurrent`, `advanceAutoSkip`, `mediaSession`, `scheduleUserSkipLoad`), `src/lib/playbackCore.ts` (`computeOrder`, `computeMoveQueue`, `buildSessionSnapshot`, `normalizeRestoredSession`) | `verify/tla/PlaybackFixed.tla`, `verify/prove_invariants.py`, `src/__tests__/history_properties.test.ts` | `QueueSizeMatchesOrder` (bijection + empty `pos=-1`), `AutoSkipBounded` (no infinite loop in `repeat='all'`), `MediaPauseNeverStarts`, `NoStuckLoadInFlight`, duplicate-track `moveQueueTrack` slot tracking, `>500` snapshot window preserves active track & `wasPlaying=false` |
| Session likes, logout, lyrics & dialogs | `src/lib/session.ts` (`toggleLike`, `logoutSession`), `src/views/SettingsView.vue` (`logout`), `src/views/NowPlayingView.vue` (`loadTrackLyric`, `onLocalLyrics`), `src/lib/dialog.ts` (`show`) | `verify/tla/SessionLikeAndLogoutFixed.tla`, `verify/prove_invariants.py`, `src/__tests__/history_properties.test.ts`, `src/__tests__/structural_invariants.test.ts` | `CommittedLikePreserved` (per-ID rollback never clobbers concurrent likes), `LogoutClearsUserState`, `LyricsMatchCurrentTrack` (`lyricReqSeq` guard), superseded dialog cancels with previous dialog's kind |
| Parsing, persistence & local playlists | `src-tauri/src/ncm.rs` (`parse_lrc_time`, `parse_lrc`, `merge_translations`, `merge_liked_order`), `src-tauri/src/settings.rs` (`sanitize_session`, `track_playable`, `clamp_audio_cache_max_mb`), `src-tauri/src/artists.rs` (`split_artists`), `src-tauri/src/local_playlists.rs` (`create`, `remove_track`, `move_track`), `src/lib/updater.ts` (`cmpVersion`) | `verify/prove_invariants.py`, `src-tauri/src/prop_tests.rs`, `src/__tests__/history_properties.test.ts` | Checked `u64` LRC math + `m < 60` with hours, non-empty `±50ms` translation match, liked-list dedup + partial `at>0` recency sort, Android `content://` preserved in `sanitize_session`, PUA-safe `split_artists`, unique local playlist IDs, `remove_track` never deletes mismatched `track_id`, `cmpVersion` strict weak order without `NaN` |
| Platform / CSS / packaging regressions | `src/components/TrackFilter.vue`, `src/components/TrackList.vue`, `src/components/SmSelect.vue`, `src/views/NowPlayingView.vue`, `src/lib/appMenu.ts`, `src/App.vue`, `src-tauri/src/lib.rs`, `SlimNativePlugin.kt` | `src/__tests__/structural_invariants.test.ts` | Regression guards for all 40 historical bug commits (unscoped overlay CSS, Teleport overlays, `single_instance` order, `RunEvent::Reopen`, Android `latest.json` update URL, Rust/Kotlin `TRANS_MIDS` parity) |

## Maintenance rule

When modifying any covered state machine or pure invariant:
1. Update the matching `.tla` model or Z3 formula in `verify/` so the model still faithfully reflects the code.
2. Run `bash verify/run.sh`.
3. Do not weaken an invariant to silence a failure without documenting why the domain contract changed.

## Baseline

Synced against `slim-music` `v0.12.13` post-hardening (initial baseline `432a717`). Requires `uv` (for `z3-solver`), `mise` with `java@temurin-25` + `http:tla2tools@1.7.4` (or `/statechart`), `cargo`, and `node` (`vitest`).
