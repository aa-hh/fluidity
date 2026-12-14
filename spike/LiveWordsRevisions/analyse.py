"""AA-547 spike: how much the bubble above the pill moves under each way of handling revisions.

Usage: python3 analyse.py <capture-dir> [suffix] [replay-clip]
Reads run-full<suffix>.jsonl, run-tail4<suffix>.jsonl and run-tail8<suffix>.jsonl (from LiveWordsRevisions) and
widths.json (from measure.swift), prints numbers only, and writes data<suffix>.json for the replay page: every
option's previews for one clip, and the per-minute figures. The replay clip's runs are kept out of the figures.

The bubble is modelled as RimWords lays it out: words of their measured width at 11 pt, one space apart,
wrapped at 280 pt (300 pt wide, 10 pt padding each side).
"""
import json
import os
import re
import sys

D = sys.argv[1]
SUFFIX = sys.argv[2] if len(sys.argv) > 2 else ""
REPLAY = sys.argv[3] if len(sys.argv) > 3 else None
WIDTHS = json.load(open(f"{D}/widths.json"))
SPACE = WIDTHS[" "]
INNER = 300 - 2 * 10


def width(w):
    return WIDTHS.get(w, 6 * len(w))


def runs(name):
    path = f"{D}/run-{name}{SUFFIX}.jsonl"
    return [json.loads(l) for l in open(path)] if os.path.exists(path) else []


def norm(w):
    return re.sub(r"[^a-z0-9']", "", w.lower())


def plain(text):
    """Option S3: lowercase words, no punctuation, hyphenated words split."""
    return [w for w in (norm(p) for p in re.split(r"[\s\-]+", text)) if w]


def diff(a, b, key=norm):
    """RimWords.diff: keep/drop/insert, ties drop the earlier occurrence. Returns (ops, map old->new)."""
    na, nb = [key(x) for x in a], [key(x) for x in b]
    n, m = len(na), len(nb)
    t = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n - 1, -1, -1):
        for j in range(m - 1, -1, -1):
            t[i][j] = t[i + 1][j + 1] + 1 if na[i] == nb[j] else max(t[i + 1][j], t[i][j + 1])
    ops, i, j = [], 0, 0
    while i < n or j < m:
        if i < n and j < m and na[i] == nb[j] and t[i + 1][j] < t[i][j]:
            ops.append(("keep", i, j)); i += 1; j += 1
        elif i < n and (j >= m or t[i + 1][j] >= t[i][j + 1]):
            ops.append(("drop", i, None)); i += 1
        else:
            ops.append(("insert", None, j)); j += 1
    return ops


def layout(words):
    """Line and x of each word, wrapped the way RimWords.layout wraps."""
    out, x, line = [], 0, 0
    for w in words:
        wd = width(w)
        if x > 0 and x + wd > INNER:
            line += 1
            x = 0
        out.append((line, x))
        x += wd + SPACE
    return out


def layout_locked(words, breaks):
    """Option L2: lines already finished keep their breaks (word counts per line); only the last line wraps."""
    out, i = [], 0
    for line, count in enumerate(breaks):
        x = 0
        for _ in range(count):
            if i >= len(words):
                break
            out.append((line, x)); x += width(words[i]) + SPACE; i += 1
    rest = layout(words[i:])
    base = len(breaks)
    out += [(base + l, x) for l, x in rest]
    return out


# What the model does


def revisions(run):
    """Every change between one preview and the next, except words added at the end."""
    kinds = {"punctuation or capitals": 0, "word changed": 0, "word added before the end": 0, "word removed": 0}
    back_lines = {"line being spoken": 0, "1 line up": 0, "2 lines up": 0, "3 or more up": 0}
    passes_with_change = 0
    prev = []
    for _, text in run["previews"]:
        cur = text.split()
        if not prev:
            prev = cur
            continue
        lines = layout(cur)
        last_line = lines[-1][0] if lines else 0
        changed_at = []
        ops = diff(prev, cur)
        # Inserts after the last keep or drop are new words at the end, not revisions.
        last = max((n for n, o in enumerate(ops) if o[0] != "insert"), default=-1)
        k = 0
        while k <= last:
            op, i, j = ops[k]
            if op == "keep":
                if prev[i] != cur[j]:
                    kinds["punctuation or capitals"] += 1; changed_at.append(j)
            elif op == "drop":
                # A drop with an insert right after it is one changed word.
                if k + 1 < len(ops) and ops[k + 1][0] == "insert":
                    kinds["word changed"] += 1; changed_at.append(ops[k + 1][2])
                    k += 1
                else:
                    kinds["word removed"] += 1
                    later = [o[2] for o in ops[k:] if o[2] is not None]
                    changed_at.append(later[0] if later else max(0, len(cur) - 1))
            else:
                kinds["word added before the end"] += 1; changed_at.append(j)
            k += 1
        for j in changed_at:
            # A preview that comes back empty counts its removals on the line being spoken.
            up = last_line - lines[min(j, len(lines) - 1)][0] if lines else 0
            key = ["line being spoken", "1 line up", "2 lines up"][up] if up < 3 else "3 or more up"
            back_lines[key] += 1
        if changed_at:
            passes_with_change += 1
        prev = cur
    return kinds, back_lines, passes_with_change


# What the bubble shows under each option


def show_positional(old, new_words):
    return new_words, [(i, i) for i in range(min(len(old), len(new_words)))]


def show_diff(old, new_words):
    return new_words, [(o[1], o[2]) for o in diff(old, new_words) if o[0] == "keep"]


def frozen_then(frozen, latest):
    """The frozen words, then whatever the latest preview has after the last frozen word it still agrees with."""
    if not frozen:
        return latest
    ops = diff(frozen, latest)
    consumed, after, k = 0, 0, 0
    # Walk until every frozen word is accounted for; latest words inside that stretch are dropped.
    while k < len(ops) and consumed < len(frozen):
        op, i, j = ops[k]
        if op == "keep":
            consumed += 1; after = j + 1
        elif op == "drop":
            consumed += 1
            # A drop followed by an insert is the model replacing that frozen word: the frozen one wins.
            if k + 1 < len(ops) and ops[k + 1][0] == "insert":
                after = ops[k + 1][2] + 1; k += 1
        else:
            after = j + 1
        k += 1
    return frozen + latest[after:]


ANCHOR = int(os.environ.get("ANCHOR", "3"))


def give_way(frozen, latest):
    """Settled words win wherever the line-up is sure: a change with at least ANCHOR matched settled words
    after it. Nearer the end of the settled words, a one-for-one swap still keeps the settled words; a change
    in the number of words gives way from there, so a word is never dropped or shown twice for good.
    Returns the settled words kept and where latest continues after them."""
    ops = diff(frozen, latest)
    shift, k = 0, 0
    while k < len(ops):
        if ops[k][0] == "keep":
            k += 1; continue
        run = []
        while k < len(ops) and ops[k][0] != "keep":
            run.append(ops[k]); k += 1
        left = [o[1] for o in run if o[0] == "drop"]
        right = [o[2] for o in run if o[0] == "insert"]
        first = left[0] if left else right[0] - shift
        if first >= len(frozen):
            break  # new words after the settled ones
        anchored = sum(1 for o in ops[k:] if o[0] == "keep") >= ANCHOR
        if not anchored and len(right) != len(left) and right:
            return frozen[:first], first + shift
        if not anchored and left and left[-1] == len(frozen) - 1:
            return frozen, first + shift + min(len(left), len(right))
        shift += len(right) - len(left)
    return frozen, len(frozen) + shift


class Option:
    def __init__(self, name, source="full", plain_text=False, match="diff", settle=0, freeze_lines=False,
                 pause_only=False, lock_lines=False, give_way=False):
        self.name, self.source, self.plain, self.match = name, source, plain_text, match
        self.settle, self.freeze_lines, self.pause_only, self.lock_lines = settle, freeze_lines, pause_only, lock_lines
        self.give_way = give_way

    def frames(self, run, final_words):
        """What the bubble shows after each preview: (time, words, lines) plus the counts of movement."""
        shown, frozen, recent, breaks = [], [], [], []
        counts = {"changed": 0, "slid": 0, "changed line": 0}
        frames = []
        for t, text in run["previews"]:
            latest = plain(text) if self.plain else text.split()
            recent = (recent + [latest])[-max(1, self.settle):]
            if self.settle:
                # S2: a word settles once `settle` passes in a row agree on everything up to it.
                agree = 0
                if len(recent) == self.settle:
                    while agree < len(latest) and all(agree < len(r) and r[agree] == latest[agree] for r in recent):
                        agree += 1
                if self.give_way:
                    frozen, start = give_way(frozen, latest)
                    if agree > start:
                        extra = latest[start:agree]
                        frozen, start = frozen + extra, agree
                    target = frozen + latest[start:]
                else:
                    if agree:
                        frozen = frozen_then(frozen, latest[:agree])
                    target = frozen_then(frozen, latest)
            elif self.freeze_lines and shown:
                lines = layout(shown)
                last = lines[-1][0]
                keep = sum(1 for l, _ in lines if l < last)
                target = frozen_then(shown[:keep], latest)
            elif self.pause_only and shown:
                speaking = any(s <= t <= e + 0.6 for _, s, e in final_words)
                target = frozen_then(shown[:max(0, len(shown) - 4)], latest) if speaking else latest
            else:
                target = latest
            pairs = show_positional(shown, target)[1] if self.match == "position" else show_diff(shown, target)[1]
            old_lay = layout_locked(shown, breaks) if self.lock_lines else layout(shown)
            if self.lock_lines:
                new_lay = layout_locked(target, breaks)
                # A line is finished once a word starts the line after it.
                breaks = [sum(1 for l, _ in new_lay if l == n) for n in range(new_lay[-1][0])] if new_lay else []
            else:
                new_lay = layout(target)
            kept = set()
            for i, j in pairs:
                kept.add(j)
                if shown[i] != target[j]:
                    counts["changed"] += 1
                if old_lay[i][0] != new_lay[j][0]:
                    counts["changed line"] += 1
                elif abs(old_lay[i][1] - new_lay[j][1]) > 0.5:
                    counts["slid"] += 1
            # Words that appear anywhere but at the end, and words that disappear, are changes too.
            first_new = max(kept) + 1 if kept else 0
            counts["changed"] += sum(1 for j in range(len(target)) if j not in kept and j < first_new)
            counts["changed"] += len(shown) - len(pairs)
            shown = target
            frames.append([round(t, 3), " ".join(shown)])
        final_plain = plain(run["final"]) if self.plain else run["final"].split()
        ops = diff(shown, final_plain)
        wrong = sum(1 for o in ops if o[0] != "keep")
        # Words the final transcript has that the bubble lacks, beyond one-for-one swaps.
        self.missing = getattr(self, "missing", 0) + max(0, sum(o[0] == "insert" for o in ops) - sum(o[0] == "drop" for o in ops))
        overflow = 0
        if self.lock_lines and shown:
            lay = layout_locked(shown, breaks)
            ends = {}
            for (l, x), w in zip(lay, shown):
                ends[l] = x + width(w)
            overflow = max(0, max(ends.values()) - INNER)
        return frames, counts, wrong, overflow


OPTIONS = [
    Option("Today: match by position", match="position"),
    Option("A1 match by content"),
    Option("A1 + L2 keep finished line breaks", lock_lines=True),
    Option("A1 + S3 no punctuation or capitals", plain_text=True),
    Option("A1 + S2 settle after 2 passes agree", settle=2),
    Option("A1 + S2 settle after 3 passes agree", settle=3),
    Option("A1 + S2 settle 2, give way on word changes", settle=2, give_way=True),
    Option("A1 + A2 freeze lines above", freeze_lines=True),
    Option("A1 + A3 older words change at pauses", pause_only=True),
    Option("A1 + S1 re-run last 4 s only", source="tail4"),
    Option("A1 + S1 re-run last 8 s only", source="tail8"),
    Option("A1 + S3 + S2 settle after 2", plain_text=True, settle=2),
    Option("A1 + S3 + L2", plain_text=True, lock_lines=True),
    Option("A1 + S2 settle 2 + L2", settle=2, lock_lines=True),
]


def main():
    data = {name: runs(name) for name in ("full", "tail4", "tail8")}
    everything = data["full"]
    full = [r for r in everything if r["clip"] != REPLAY]
    minutes = sum(r["duration"] for r in full) / 60
    print(f"{len(full)} recordings, {minutes:.1f} min of audio, {sum(len(r['previews']) for r in full)} previews")
    comp = sorted(c for r in full for c in r["computes"])
    print(f"preview pass time median {comp[len(comp)//2]*1000:.0f} ms, p90 {comp[int(len(comp)*.9)]*1000:.0f} ms, "
          f"max {comp[-1]*1000:.0f} ms")

    print("\n## What the model changes between passes (words added at the end not counted), per minute")
    tk, tb, tp = {}, {}, 0
    for r in full:
        k, b, p = revisions(r)
        for x, v in k.items(): tk[x] = tk.get(x, 0) + v
        for x, v in b.items(): tb[x] = tb.get(x, 0) + v
        tp += p
    total = max(1, sum(tk.values()))
    for x, v in tk.items(): print(f"  {x:28s} {v/minutes:6.1f}/min  ({v/total:.0%})")
    print(f"  passes with a change: {tp} of {sum(len(r['previews']) for r in full)}")
    print("  where the changed word sits:")
    for x, v in tb.items(): print(f"    {x:20s} {v/total:.0%}")

    print("\n## What the bubble does, per minute of speech")
    print(f"  {'option':44s} {'changed':>8s} {'slid':>6s} {'changed line':>13s} {'wrong at end':>13s}")
    summary, replay = [], []
    pick = next((r for r in everything if r["clip"] == REPLAY), None)
    for opt in OPTIONS:
        source = {r["clip"]: r for r in data[opt.source]}
        if not source:
            continue
        sums = {"changed": 0, "slid": 0, "changed line": 0}
        wrong_total, words_total, overflow_max = 0, 0, 0
        for r in full:
            run = source.get(r["clip"])
            if not run:
                continue
            frames, counts, wrong, overflow = opt.frames(run, r["finalWords"])
            for x in sums: sums[x] += counts[x]
            wrong_total += wrong
            words_total += len(r["final"].split())
            overflow_max = max(overflow_max, overflow)
        row = {"name": opt.name, "changed": sums["changed"] / minutes, "slid": sums["slid"] / minutes,
               "changedLine": sums["changed line"] / minutes, "wrong": wrong_total / max(1, words_total),
               "overflow": overflow_max if opt.lock_lines else None}
        summary.append(row)
        extra = f"  (line runs up to {overflow_max:.0f} pt past the edge)" if opt.lock_lines else ""
        extra += f"  missing words {getattr(opt, 'missing', 0)}"
        print(f"  {opt.name:44s} {row['changed']:8.1f} {row['slid']:6.1f} {row['changedLine']:13.1f} "
              f"{row['wrong']:12.1%}{extra}")
        if pick and pick["clip"] in source:
            frames = opt.frames(source[pick["clip"]], pick["finalWords"])[0]
            replay.append({"name": opt.name, "match": opt.match, "lock": opt.lock_lines, "frames": frames})
    out = {"minutes": minutes, "recordings": len(full), "summary": summary, "options": replay,
           "kinds": {k: v / minutes for k, v in tk.items()}, "where": {k: v / total for k, v in tb.items()}}
    if pick:
        out.update(clip=pick["clip"], duration=pick["duration"], final=pick["final"])
    json.dump(out, open(f"{D}/data{SUFFIX}.json", "w"))
    print(f"\ndata{SUFFIX}.json written" + (f", replay clip {pick['clip']} ({pick['duration']:.0f} s)" if pick else ""))


main()
