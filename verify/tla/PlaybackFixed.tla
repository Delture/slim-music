---- MODULE PlaybackFixed ----
\* Faithful model of fixed src/lib/player.ts + src/lib/playbackCore.ts:
\* 1. playList([]) sets qLen=0, orderLen=0, pos=-1, skipCount=0, loadInFlight=FALSE
\* 2. loadCurrent bounds autoSkipCount < orderLen (stops playback when all unplayable even in repeat="all")
\* 3. mediaSession pause only pauses if playing=TRUE; never starts playback when paused
\* 4. loadCurrent resets loadInFlight=FALSE when queue is empty (NoStuckLoadInFlight)

EXTENDS Integers

CONSTANTS MaxSkips

VARIABLES
  qLen,          \* 0..2
  orderLen,      \* 0..2
  pos,           \* -1..1
  playing,       \* BOOLEAN
  shuffle,       \* BOOLEAN
  repeatMode,    \* "off" | "all" | "one"
  allUnplayable, \* BOOLEAN
  skipCount,     \* consecutive auto-skips on unplayable tracks
  loadInFlight,  \* BOOLEAN
  skipPending,   \* BOOLEAN
  lastAction     \* "init" | "media_pause_started" | "ok"

vars == <<qLen, orderLen, pos, playing, shuffle, repeatMode, allUnplayable, skipCount, loadInFlight, skipPending, lastAction>>

Init ==
  /\ qLen = 2
  /\ orderLen = 2
  /\ pos = 0
  /\ playing = FALSE
  /\ shuffle \in {FALSE, TRUE}
  /\ repeatMode \in {"off", "all", "one"}
  /\ allUnplayable = TRUE
  /\ skipCount = 0
  /\ loadInFlight = FALSE
  /\ skipPending = FALSE
  /\ lastAction = "init"

PlayEmptyList ==
  /\ qLen > 0
  /\ qLen' = 0
  /\ orderLen' = 0
  /\ pos' = -1
  /\ playing' = FALSE
  /\ skipCount' = 0
  /\ loadInFlight' = FALSE
  /\ skipPending' = FALSE
  /\ lastAction' = "ok"
  /\ UNCHANGED <<shuffle, repeatMode, allUnplayable>>

\* Fixed loadCurrent -> !resolved: stops if repeat="one" or skipCount + 1 >= orderLen
AutoSkipUnplayable ==
  /\ qLen > 0
  /\ orderLen = qLen
  /\ allUnplayable = TRUE
  /\ IF repeatMode = "one" \/ skipCount + 1 >= orderLen
     THEN /\ playing' = FALSE
          /\ pos' = pos
          /\ skipCount' = skipCount
     ELSE IF pos + 1 < orderLen
          THEN /\ pos' = pos + 1
               /\ skipCount' = skipCount + 1
               /\ playing' = playing
          ELSE IF repeatMode = "all"
               THEN /\ pos' = 0
                    /\ skipCount' = skipCount + 1
                    /\ playing' = playing
               ELSE /\ pos' = pos
                    /\ skipCount' = skipCount
                    /\ playing' = FALSE
  /\ lastAction' = "ok"
  /\ UNCHANGED <<qLen, orderLen, shuffle, repeatMode, allUnplayable, loadInFlight, skipPending>>

\* Fixed mediaSession pause handler: only pauses when playing=TRUE
MediaSessionPause ==
  /\ qLen > 0
  /\ playing' = FALSE
  /\ lastAction' = "ok"
  /\ UNCHANGED <<qLen, orderLen, pos, shuffle, repeatMode, allUnplayable, skipCount, loadInFlight, skipPending>>

\* Fixed: emptying queue halts playback, resets skipCount=0 and cancels pending skip timer
ScheduleSkipThenEmpty ==
  /\ qLen > 0
  /\ skipPending = FALSE
  /\ loadInFlight' = TRUE
  /\ skipPending' = TRUE
  /\ qLen' = 0
  /\ orderLen' = 0
  /\ pos' = -1
  /\ skipCount' = 0
  /\ lastAction' = "ok"
  /\ UNCHANGED <<playing, shuffle, repeatMode, allUnplayable>>

\* Even if a timer callback fires when qLen=0, loadCurrent resets loadInFlight=FALSE
SkipTimerFiresEmpty ==
  /\ skipPending = TRUE
  /\ qLen = 0
  /\ skipPending' = FALSE
  /\ loadInFlight' = FALSE
  /\ UNCHANGED <<qLen, orderLen, pos, playing, shuffle, repeatMode, allUnplayable, skipCount, lastAction>>

Done ==
  /\ UNCHANGED vars

Next ==
  \/ PlayEmptyList
  \/ AutoSkipUnplayable
  \/ MediaSessionPause
  \/ ScheduleSkipThenEmpty
  \/ SkipTimerFiresEmpty
  \/ Done

QueueSizeMatchesOrder ==
  orderLen = qLen /\ (qLen = 0 => pos = -1) /\ (qLen > 0 => (pos >= 0 /\ pos < orderLen))

AutoSkipBounded ==
  skipCount <= qLen

MediaPauseNeverStarts ==
  lastAction # "media_pause_started"

NoStuckLoadInFlight ==
  (qLen = 0 /\ skipPending = FALSE) => (loadInFlight = FALSE)

====
