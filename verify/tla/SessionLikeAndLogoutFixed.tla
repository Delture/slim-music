---- MODULE SessionLikeAndLogoutFixed ----
\* Faithful model of fixed src/lib/session.ts, SettingsView.vue, and NowPlayingView.vue:
\* 1. toggleLike tracks per-ID sequence token and rolls back ONLY that single ID (never clobbers B)
\* 2. logoutSession clears profile, likedIds, playlistCache, and likeOpSeq
\* 3. NowPlayingView loadTrackLyric checks seq == lyricReqSeq /\ t.id == trackId before applyLyric

EXTENDS Integers

VARIABLES
  loggedIn,      \* BOOLEAN
  likedA,        \* BOOLEAN
  likedB,        \* BOOLEAN
  opAPending,    \* BOOLEAN
  opBCommitted,  \* BOOLEAN
  cacheHasUser,  \* BOOLEAN
  curTrack,      \* 1 | 2
  lyricSeq,      \* current lyricReqSeq
  reqASeq,       \* seq captured by track 1 request
  lyricReqA,     \* BOOLEAN
  displayedLyric \* 0 | 1 | 2

vars == <<loggedIn, likedA, likedB, opAPending, opBCommitted, cacheHasUser, curTrack, lyricSeq, reqASeq, lyricReqA, displayedLyric>>

Init ==
  /\ loggedIn = TRUE
  /\ likedA = FALSE
  /\ likedB = FALSE
  /\ opAPending = FALSE
  /\ opBCommitted = FALSE
  /\ cacheHasUser = TRUE
  /\ curTrack = 1
  /\ lyricSeq = 1
  /\ reqASeq = 1
  /\ lyricReqA = TRUE
  /\ displayedLyric = 0

StartToggleA ==
  /\ loggedIn = TRUE
  /\ opAPending = FALSE
  /\ likedA = FALSE
  /\ opAPending' = TRUE
  /\ likedA' = TRUE
  /\ UNCHANGED <<loggedIn, likedB, opBCommitted, cacheHasUser, curTrack, lyricSeq, reqASeq, lyricReqA, displayedLyric>>

ToggleBCommits ==
  /\ loggedIn = TRUE
  /\ opBCommitted = FALSE
  /\ likedB' = TRUE
  /\ opBCommitted' = TRUE
  /\ UNCHANGED <<loggedIn, likedA, opAPending, cacheHasUser, curTrack, lyricSeq, reqASeq, lyricReqA, displayedLyric>>

\* Fixed per-ID rollback: touches ONLY likedA, leaves likedB untouched
ToggleAFailsRollback ==
  /\ opAPending = TRUE
  /\ opAPending' = FALSE
  /\ likedA' = FALSE
  /\ UNCHANGED <<loggedIn, likedB, opBCommitted, cacheHasUser, curTrack, lyricSeq, reqASeq, lyricReqA, displayedLyric>>

\* Fixed logoutSession: clears likedA, likedB, cacheHasUser, and cancels pending opA seq
LogoutFixed ==
  /\ loggedIn = TRUE
  /\ loggedIn' = FALSE
  /\ likedA' = FALSE
  /\ likedB' = FALSE
  /\ opAPending' = FALSE
  /\ cacheHasUser' = FALSE
  /\ UNCHANGED <<opBCommitted, curTrack, lyricSeq, reqASeq, lyricReqA, displayedLyric>>

\* Switch track 1 -> 2 bumps lyricSeq = 2 and sets displayedLyric = 2
SwitchToTrack2 ==
  /\ curTrack = 1
  /\ curTrack' = 2
  /\ lyricSeq' = 2
  /\ displayedLyric' = 2
  /\ UNCHANGED <<loggedIn, likedA, likedB, opAPending, opBCommitted, cacheHasUser, reqASeq, lyricReqA>>

\* Fixed: stale track 1 response sees reqASeq # lyricSeq \/ curTrack # 1 -> discarded!
StaleLyricAArrives ==
  /\ lyricReqA = TRUE
  /\ curTrack = 2
  /\ lyricReqA' = FALSE
  /\ displayedLyric' = IF reqASeq = lyricSeq /\ curTrack = 1 THEN 1 ELSE displayedLyric
  /\ UNCHANGED <<loggedIn, likedA, likedB, opAPending, opBCommitted, cacheHasUser, curTrack, lyricSeq, reqASeq>>

Done ==
  /\ UNCHANGED vars

Next ==
  \/ StartToggleA
  \/ ToggleBCommits
  \/ ToggleAFailsRollback
  \/ LogoutFixed
  \/ SwitchToTrack2
  \/ StaleLyricAArrives
  \/ Done

CommittedLikePreserved ==
  (loggedIn /\ opBCommitted) => likedB = TRUE

LogoutClearsUserState ==
  (~loggedIn) => (likedA = FALSE /\ likedB = FALSE /\ cacheHasUser = FALSE)

LyricsMatchCurrentTrack ==
  (displayedLyric = 0) \/ (displayedLyric = curTrack)

====
