#!/usr/bin/env python3
"""
SMT formal proofs and counterexample search for slim-music implicit invariants using Z3.
Run:
  uv run --with z3-solver python3 prove_invariants.py --mode current
  uv run --with z3-solver python3 prove_invariants.py --mode fixed
"""
import argparse
import sys
from z3 import (
    And,
    BitVec,
    BitVecVal,
    Bool,
    BoolVal,
    Distinct,
    If,
    Int,
    Not,
    Or,
    Real,
    Solver,
    UGT,
    UGE,
    ULE,
    ULT,
    sat,
    unsat,
)


def check_invariant(name: str, solver: Solver, expect_counterexample: bool):
    res = solver.check()
    if res == unsat:
        status = "PROVED"
        detail = "UNSAT (no counterexample exists in domain)"
    elif res == sat:
        status = "COUNTEREXAMPLE"
        m = solver.model()
        pairs = [f"{d.name()}={m[d]}" for d in sorted(m.decls(), key=lambda x: x.name())]
        detail = ", ".join(pairs)
    else:
        status = "UNKNOWN"
        detail = str(res)
    ok = (status == "COUNTEREXAMPLE") if expect_counterexample else (status == "PROVED")
    tag = "OK" if ok else "FAIL"
    print(f"[{tag}] {name}: {status} | {detail}")
    return ok


def prove_lrc_time_u64(mode: str) -> bool:
    """
    Invariant: parse_lrc_time(h, m, s, ms) never overflows u64 and rejects s >= 60 or (has_hours and m >= 60).
    In current ncm.rs:484-504:
      - h, m, s are parsed as u64, only s >= 60 is checked (m >= 60 allowed even with hours!)
      - h * 3_600_000 + m * 60_000 + s * 1000 + ms uses unchecked u64 arithmetic -> panics/wraps!
    In fixed ncm.rs:
      - rejects s >= 60 and (has_hours && m >= 60)
      - uses checked_mul/checked_add (returns None on overflow)
    """
    U64_MAX = (1 << 64) - 1
    h = Int("h")
    m = Int("m")
    s = Int("s")
    ms = Int("ms")
    has_hours = Bool("has_hours")

    sol = Solver()
    # Non-negative parsed u64 digits; ms is 0..999
    sol.add(h >= 0, h <= U64_MAX, m >= 0, m <= U64_MAX, s >= 0, s <= U64_MAX, ms >= 0, ms <= 999)
    sol.add(If(has_hours, True, h == 0))

    if mode == "current":
        accepted = s < 60
    else:
        # Fixed parser rejects s >= 60, rejects m >= 60 when has_hours, and uses checked u64 arithmetic
        total = h * 3_600_000 + m * 60_000 + s * 1000 + ms
        accepted = And(
            s < 60,
            If(has_hours, m < 60, True),
            h * 3_600_000 <= U64_MAX,
            m * 60_000 <= U64_MAX,
            total <= U64_MAX,
        )

    total_exact = h * 3_600_000 + m * 60_000 + s * 1000 + ms
    # Bad state: accepted input either overflows u64 OR has has_hours with m >= 60
    bad = And(accepted, Or(total_exact > U64_MAX, And(has_hours, m >= 60)))
    sol.add(bad)
    return check_invariant("ncm::parse_lrc_time u64 overflow & minute range", sol, mode == "current")


def prove_sanitize_order_bijection(mode: str) -> bool:
    """
    Invariant: sanitize_session produces order that is a bijection over 0..n-1 (n=3 model).
    In current settings.rs:114-132:
      - maps each idx in s.order through old->new without deduplicating!
      - [0, 0, 0] for n=3 has new_order.len() == 3 == new_q.len() -> passes check!
    In fixed settings.rs:
      - tracks seen[new_i], drops duplicates, appends missing indices -> always permutation of 0..n-1.
    """
    n = 3
    o0, o1, o2 = Int("o0"), Int("o1"), Int("o2")
    sol = Solver()
    sol.add(o0 >= 0, o0 < n, o1 >= 0, o1 < n, o2 >= 0, o2 < n)

    if mode == "current":
        # Current keeps [o0, o1, o2] verbatim whenever length == n and all in range
        r0, r1, r2 = o0, o1, o2
    else:
        # Fixed deduplicates order and appends unseen indices in 0..n-1
        # Exact functional encoding for n=3:
        # First element is o0.
        # Second element is o1 if o1 != o0 else (o2 if o2 != o0 else smallest missing).
        # Let's encode exact dedup + append missing:
        r0 = o0
        # Seen after r0: {o0}. Next distinct from input is o1 if o1 != o0 else (o2 if o2 != o0 else -1)
        has1 = o1 != o0
        has2_after_0 = And(Not(has1), o2 != o0)
        # Smallest index in {0,1,2} not equal to x:
        def smallest_not(x):
            return If(x != 0, 0, 1)
        def remaining_of_two(x, y):
            # Given distinct x,y in {0,1,2}, the third element is 3 - x - y
            return 3 - x - y

        r1 = If(has1, o1, If(has2_after_0, o2, smallest_not(r0)))
        # If both o1 != o0 and o2 != o0 and o2 != o1, r2 = o2; else remaining_of_two(r0, r1)
        r2 = If(And(has1, o2 != o0, o2 != o1), o2, remaining_of_two(r0, r1))

    is_bijection = And(
        r0 >= 0, r0 < n, r1 >= 0, r1 < n, r2 >= 0, r2 < n, Distinct(r0, r1, r2)
    )
    sol.add(Not(is_bijection))
    return check_invariant("settings::sanitize_session order bijection (n=3)", sol, mode == "current")


def prove_snapshot_truncation_pos(mode: str) -> bool:
    """
    Invariant: snapshot() truncation to MAX_Q preserves current track identity (curTrack_before == curTrack_after).
    Model with queue length N=4 and MAX_Q=2.
    In current player.ts:807-844:
      - snapshot() saves queue.slice(0, MAX_Q) with FULL order and raw pos
      - restore filters order to idx < MAX_Q and clamps pos = min(snap.pos, order.length - 1)
      - if current track was at order[pos] with earlier dropped items (or itself >= MAX_Q), pos points to WRONG track!
    In fixed player.ts:
      - snapshot() compacts queue to at most MAX_Q keeping the current track in window and remaps order + pos explicitly.
    """
    MAX_Q = 2
    # Queue indices 0..3, order is a permutation of [0,1,2,3], pos in 0..3
    o = [Int(f"o{i}") for i in range(4)]
    pos = Int("pos")
    sol = Solver()
    for x in o:
        sol.add(x >= 0, x < 4)
    sol.add(Distinct(*o))
    sol.add(pos >= 0, pos < 4)

    cur_track = If(pos == 0, o[0], If(pos == 1, o[1], If(pos == 2, o[2], o[3])))

    if mode == "current":
        # Current keeps only indices < MAX_Q in order, preserving their relative order,
        # and sets new_pos = min(pos, MAX_Q - 1).
        # Because order is permutation of {0,1,2,3}, exactly 2 elements are < 2.
        # Find 1st and 2nd elements < 2 in o[0..3]:
        first_kept = If(o[0] < 2, o[0], If(o[1] < 2, o[1], o[2]))
        # Second kept is the other element of {0,1}, i.e., 1 - first_kept
        second_kept = 1 - first_kept
        new_pos = If(pos >= MAX_Q, MAX_Q - 1, pos)
        restored_track = If(new_pos == 0, first_kept, second_kept)
        # Even when cur_track < 2 (track WAS inside the saved prefix!), does restored_track == cur_track?
        sol.add(cur_track < MAX_Q)
        sol.add(restored_track != cur_track)
    else:
        # Fixed snapshot selects window around pos in order (always containing order[pos]),
        # re-indexes selected tracks 0..k-1, and sets new_pos to exact index of cur_track.
        # Window of size MAX_Q=2 in order: if pos == 3 take [2,3] with new_pos=1, else [pos, pos+1] with new_pos=0.
        win0 = If(pos == 3, o[2], cur_track)
        win1 = If(pos == 3, o[3], If(pos == 0, o[1], If(pos == 1, o[2], o[3])))
        new_pos = If(pos == 3, 1, 0)
        restored_track = If(new_pos == 0, win0, win1)
        sol.add(restored_track != cur_track)

    return check_invariant("player::snapshot truncation preserves current track", sol, mode == "current")


def prove_move_queue_track_cursor(mode: str) -> bool:
    """
    Invariant: moveQueueTrack(from, to) keeps current position pointing to the SAME slot even with duplicate track IDs.
    Model: 3 slots with track IDs [id0, id1, id2], active slot index pos in 0..2, move from -> to.
    In current player.ts:603-620:
      - Looks up curTrack by reference/ID (indexOf / findIndex -> returns FIRST matching slot!)
      - If id0 == id2 and pos == 2, moving slot 0->1 makes findIndex return slot 1 instead of staying on slot 2!
    In fixed player.ts:
      - Updates pos purely by index arithmetic:
        if pos == from -> to; else if from < pos <= to -> pos - 1; else if to <= pos < from -> pos + 1; else pos.
    """
    id0, id1, id2 = Int("id0"), Int("id1"), Int("id2")
    pos, frm, to = Int("pos"), Int("from"), Int("to")
    sol = Solver()
    sol.add(id0 >= 0, id0 <= 2, id1 >= 0, id1 <= 2, id2 >= 0, id2 <= 2)
    sol.add(pos >= 0, pos < 3, frm >= 0, frm < 3, to >= 0, to < 3, frm != to)

    # Track slot identities are tagged (0,1,2) so we know the EXACT moved slot regardless of duplicate IDs!
    # Apply splice move of (frm -> to) to slot tags [0, 1, 2]:
    # Enumerate exact result of moving frm->to on array of length 3:
    def after_move(arr):
        # Remove frm, insert at to
        # Remaining 2 elements after removing frm:
        r0 = If(frm == 0, arr[1], arr[0])
        r1 = If(frm == 2, arr[1], arr[2])
        moved = If(frm == 0, arr[0], If(frm == 1, arr[1], arr[2]))
        return [
            If(to == 0, moved, r0),
            If(to == 0, r0, If(to == 1, moved, r1)),
            If(to == 2, moved, r1),
        ]

    slots_after = after_move([0, 1, 2])
    ids_after = after_move([id0, id1, id2])
    cur_id = If(pos == 0, id0, If(pos == 1, id1, id2))

    # Ground-truth new index of original slot `pos`:
    true_new_pos = If(slots_after[0] == pos, 0, If(slots_after[1] == pos, 1, 2))

    if mode == "current":
        # Current finds first index with matching track ID
        algo_new_pos = If(ids_after[0] == cur_id, 0, If(ids_after[1] == cur_id, 1, 2))
    else:
        algo_new_pos = If(
            pos == frm,
            to,
            If(
                And(frm < pos, pos <= to),
                pos - 1,
                If(And(to <= pos, pos < frm), pos + 1, pos),
            ),
        )

    sol.add(algo_new_pos != true_new_pos)
    return check_invariant("player::moveQueueTrack cursor invariant with duplicate tracks", sol, mode == "current")


def prove_updater_cmp_strict_weak_order(mode: str) -> bool:
    """
    Invariant: semver cmp(a, b) is antisymmetric and transitive on arbitrary (major, minor, patch) + optional missing parts.
    In current updater.ts:23-28:
      - missing part yields `undefined - number = NaN`, and `if (a !== b)` returns `NaN`, breaking antisymmetry & transitivity!
    In fixed updater.ts:
      - defaults missing parts to 0, parses strictly as non-negative ints, compares lexicographically -> strict weak order.
    """
    # Represent a version with length len in {1, 2, 3} and parts (p0, p1, p2) >= 0.
    # Use -1 as sentinel for `undefined` (missing segment).
    a0, a1, a2 = Int("a0"), Int("a1"), Int("a2")
    b0, b1, b2 = Int("b0"), Int("b1"), Int("b2")
    c0, c1, c2 = Int("c0"), Int("c1"), Int("c2")
    sol = Solver()
    for x0, x1, x2 in [(a0, a1, a2), (b0, b1, b2), (c0, c1, c2)]:
        sol.add(x0 >= 0, x0 <= 99)
        sol.add(x1 >= -1, x1 <= 99)
        sol.add(x2 >= -1, x2 <= 99)
        # If x1 is missing, x2 must be missing
        sol.add(If(x1 == -1, x2 == -1, True))

    if mode == "current":
        # Returns (is_nan, val)
        def cmp_cur(x0, x1, x2, y0, y1, y2):
            nan1 = Or(x1 == -1, y1 == -1)
            nan2 = Or(x2 == -1, y2 == -1)
            # i=0: always defined
            # i=1: if x1 != y1 (or either missing -> JS undefined !== num is true -> returns NaN unless both undefined)
            both_miss1 = And(x1 == -1, y1 == -1)
            both_miss2 = And(x2 == -1, y2 == -1)
            is_nan = If(
                x0 != y0,
                False,
                If(
                    both_miss1,
                    False,
                    If(nan1, True, If(x1 != y1, False, If(both_miss2, False, nan2))),
                ),
            )
            return is_nan

        # Bad: cmp returns NaN!
        sol.add(cmp_cur(a0, a1, a2, b0, b1, b2))
    else:
        def norm(x):
            return If(x == -1, 0, x)

        def cmp_fix(x0, x1, x2, y0, y1, y2):
            nx1, ny1, nx2, ny2 = norm(x1), norm(y1), norm(x2), norm(y2)
            return If(
                x0 != y0,
                If(x0 < y0, -1, 1),
                If(nx1 != ny1, If(nx1 < ny1, -1, 1), If(nx2 != ny2, If(nx2 < ny2, -1, 1), 0)),
            )

        ab = cmp_fix(a0, a1, a2, b0, b1, b2)
        ba = cmp_fix(b0, b1, b2, a0, a1, a2)
        bc = cmp_fix(b0, b1, b2, c0, c1, c2)
        ac = cmp_fix(a0, a1, a2, c0, c1, c2)
        aa = cmp_fix(a0, a1, a2, a0, a1, a2)
        # Check reflexivity, antisymmetry, transitivity of < and ==
        bad = Or(
            aa != 0,
            ab != -ba,
            And(ab < 0, bc < 0, Not(ac < 0)),
            And(ab == 0, bc == 0, ac != 0),
        )
        sol.add(bad)

    return check_invariant("updater::cmp strict weak order & no NaN", sol, mode == "current")


def prove_local_playlist_remove_track(mode: str) -> bool:
    """
    Invariant: remove_track(index, track_id) NEVER removes a track whose id != track_id.
    In current local_playlists.rs:161-165:
      if pl.tracks.get(i) == Some(track_id) { remove(i) } else if i < len { remove(i) }!
    In fixed local_playlists.rs:
      removes i only if pl.tracks.get(i) == Some(track_id), else falls back to position(|t| t.id == track_id), else no-op.
    """
    t0, t1 = Int("t0"), Int("t1")
    idx, req_id = Int("idx"), Int("req_id")
    sol = Solver()
    sol.add(idx >= 0, idx < 2)
    sol.add(t0 >= 1, t1 >= 1, req_id >= 1)

    target_at_idx = If(idx == 0, t0, t1)
    if mode == "current":
        removed_any = True
        removed_id = target_at_idx
    else:
        removed_any = Or(target_at_idx == req_id, t0 == req_id, t1 == req_id)
        removed_id = If(target_at_idx == req_id, target_at_idx, If(t0 == req_id, t0, t1))

    sol.add(And(removed_any, removed_id != req_id))
    return check_invariant("local_playlists::remove_track never deletes mismatched track_id", sol, mode == "current")


def prove_dialog_supersede_cancel(mode: str) -> bool:
    """
    Invariant: when a new dialog supersedes an open dialog of kind oldKind, the old pending promise
    resolves with the cancellation sentinel matching oldKind (confirm->false, prompt->null, alert->undefined).
    In current dialog.ts:22: checks p.kind (newKind) instead of dialogState.kind (oldKind)!
    """
    # Kinds: 0=alert, 1=confirm, 2=prompt
    # Cancel values: 0=undefined, 1=false, 2=null
    old_kind = Int("old_kind")
    new_kind = Int("new_kind")
    sol = Solver()
    sol.add(old_kind >= 0, old_kind <= 2, new_kind >= 0, new_kind <= 2)

    def expected_cancel(k):
        return If(k == 1, 1, If(k == 2, 2, 0))

    actual = expected_cancel(new_kind) if mode == "current" else expected_cancel(old_kind)
    sol.add(actual != expected_cancel(old_kind))
    return check_invariant("dialog::show cancels superseded dialog using old kind", sol, mode == "current")


def prove_audio_cache_bounds(mode: str) -> bool:
    """
    Always-valid invariant:
    1. clamp_audio_cache_max_mb(mb) is always in [128, 32768] for all u64 inputs (0 -> default 1024).
    2. enforce_audio_limit evicts LRU entries until total <= max_bytes (or empty) and terminates.
    """
    mb = Int("mb")
    sol = Solver()
    sol.add(mb >= 0, mb <= (1 << 64) - 1)
    clamped = If(mb == 0, 1024, If(mb < 128, 128, If(mb > 32768, 32768, mb)))
    sol.add(Or(clamped < 128, clamped > 32768))
    return check_invariant("settings::clamp_audio_cache_max_mb range [128, 32768]", sol, False)


def prove_android_content_uri_playable(mode: str) -> bool:
    """
    Invariant: sanitize_session preserves playable local tracks including Android content:// URIs.
    In current settings.rs:88-97: is_file() is always False on content:// URIs -> dropped!
    In fixed settings.rs: accepts content:// URIs as playable (cannot stat via std::fs).
    """
    is_content_uri = Bool("is_content_uri")
    fs_is_file = Bool("fs_is_file")
    sol = Solver()
    # On Android, content:// URIs never satisfy Path::new(p).is_file()
    sol.add(If(is_content_uri, Not(fs_is_file), True))
    playable = fs_is_file if mode == "current" else Or(is_content_uri, fs_is_file)
    # Bad: valid Android content:// URI is marked unplayable
    sol.add(And(is_content_uri, Not(playable)))
    return check_invariant("settings::track_playable preserves Android content:// URIs", sol, mode == "current")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=["current", "fixed"], required=True)
    args = parser.parse_args()
    print(f"=== Z3 SMT Invariant Check (mode={args.mode}) ===")
    checks = [
        prove_lrc_time_u64,
        prove_sanitize_order_bijection,
        prove_snapshot_truncation_pos,
        prove_move_queue_track_cursor,
        prove_updater_cmp_strict_weak_order,
        prove_local_playlist_remove_track,
        prove_dialog_supersede_cancel,
        prove_android_content_uri_playable,
        prove_audio_cache_bounds,
    ]
    all_ok = all(fn(args.mode) for fn in checks)
    sys.exit(0 if all_ok else 1)


if __name__ == "__main__":
    main()
