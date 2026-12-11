---- MODULE AudioCacheFixed ----
\* Faithful model of fixed src-tauri/src/cache.rs:
\* - download_audio captures start_epoch under commit_lock; before rename+touch_lru,
\*   acquires commit_lock, re-checks clear_epoch == start_epoch /\ slot.gen == start_gen,
\*   and atomically performs rename + touch_lru under commit_lock.
\* - clear() acquires commit_lock, bumps clear_epoch and slot.gen, removes audio dir and clears lru.
\* - audio_cached_path iterates all candidates with rank >= req_rank ascending: corrupt lossless is
\*   deleted and lookup continues to valid hires.

EXTENDS Integers

VARIABLES
  dlPhase,     \* "idle" | "streaming"
  dlGen,       \* start_gen
  dlEpoch,     \* start_epoch
  slotGen,     \* slot.gen
  clearEpoch,  \* commit_lock clear_epoch
  clearedAt,   \* TRUE after clear() returned while no post-clear download started
  audioFile,   \* "none" | "valid"
  lruHasFile,  \* BOOLEAN
  losslessFile,\* "corrupt" | "none"
  hiresFile,   \* "valid"
  lookupRes    \* "unchecked" | "found_hires" | "missed"

vars == <<dlPhase, dlGen, dlEpoch, slotGen, clearEpoch, clearedAt, audioFile, lruHasFile, losslessFile, hiresFile, lookupRes>>

Init ==
  /\ dlPhase = "idle"
  /\ dlGen = 0
  /\ dlEpoch = 0
  /\ slotGen = 0
  /\ clearEpoch = 0
  /\ clearedAt = FALSE
  /\ audioFile = "none"
  /\ lruHasFile = FALSE
  /\ losslessFile = "corrupt"
  /\ hiresFile = "valid"
  /\ lookupRes = "unchecked"

StartDownload ==
  /\ dlPhase = "idle"
  /\ clearEpoch < 2
  /\ dlPhase' = "streaming"
  /\ dlGen' = slotGen
  /\ dlEpoch' = clearEpoch
  /\ clearedAt' = FALSE
  /\ UNCHANGED <<slotGen, clearEpoch, audioFile, lruHasFile, losslessFile, hiresFile, lookupRes>>

\* Atomic commit under commit_lock: check epoch & gen, then rename + touch_lru together
CommitDownloadPass ==
  /\ dlPhase = "streaming"
  /\ clearEpoch = dlEpoch
  /\ slotGen = dlGen
  /\ dlPhase' = "idle"
  /\ audioFile' = "valid"
  /\ lruHasFile' = TRUE
  /\ UNCHANGED <<dlGen, dlEpoch, slotGen, clearEpoch, clearedAt, losslessFile, hiresFile, lookupRes>>

CommitDownloadAbort ==
  /\ dlPhase = "streaming"
  /\ (clearEpoch # dlEpoch \/ slotGen # dlGen)
  /\ dlPhase' = "idle"
  /\ UNCHANGED <<dlGen, dlEpoch, slotGen, clearEpoch, clearedAt, audioFile, lruHasFile, losslessFile, hiresFile, lookupRes>>

\* Atomic clear under commit_lock: bumps clearEpoch & slotGen, drops files & lru
CacheClear ==
  /\ clearEpoch < 2
  /\ clearEpoch' = clearEpoch + 1
  /\ slotGen' = slotGen + 1
  /\ audioFile' = "none"
  /\ lruHasFile' = FALSE
  /\ clearedAt' = TRUE
  /\ UNCHANGED <<dlPhase, dlGen, dlEpoch, losslessFile, hiresFile, lookupRes>>

\* Fixed audio_cached_path: validates lossless -> corrupt -> deletes it -> continues to valid hires!
LookupHigherFixed ==
  /\ lookupRes = "unchecked"
  /\ losslessFile' = "none"
  /\ lookupRes' = IF hiresFile = "valid" THEN "found_hires" ELSE "missed"
  /\ UNCHANGED <<dlPhase, dlGen, dlEpoch, slotGen, clearEpoch, clearedAt, audioFile, lruHasFile, hiresFile>>

Done ==
  /\ dlPhase = "idle"
  /\ lookupRes # "unchecked"
  /\ UNCHANGED vars

Next ==
  \/ StartDownload
  \/ CommitDownloadPass
  \/ CommitDownloadAbort
  \/ CacheClear
  \/ LookupHigherFixed
  \/ Done

NoResurrectionAfterClear ==
  clearedAt => (audioFile = "none" /\ lruHasFile = FALSE)

ValidHigherQualityFound ==
  lookupRes # "missed"

====
