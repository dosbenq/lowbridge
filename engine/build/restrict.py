"""Turn-restriction relations -> banned edge sequences (graph.md TURN_RESTRICTIONS)."""
from collections import defaultdict

import numpy as np

from . import tags as T

EXCEPT = {"hgv": 1, "bus": 2, "delivery": 4}


def resolve(raw, g):
    """-> (sorted list of (edge_seq, applies_to, except_bits, cond_rule|None), stats Counter)."""
    from collections import Counter
    st = Counter()
    wanted = {m[1] for _, _, ms in raw.restrictions for m in ms if m[0] == "w"}
    byway = defaultdict(list)
    sel = np.flatnonzero(np.isin(g.way_id, np.fromiter(wanted, np.int64, len(wanted))))
    for e in sel:
        byway[int(g.way_id[e])].append(int(e))
    src, tgt, ref = g.e_src, g.e_tgt, g.node_ref
    out = set()
    for rid, t, members in raw.restrictions:
        kinds = [(t[k].strip(), ap, None) for k, ap in (("restriction", 0), ("restriction:hgv", 1)) if t.get(k)]
        for k, ap in (("restriction:conditional", 0), ("restriction:hgv:conditional", 1)):
            for rule in T.split_rules(t.get(k, "")):
                kind, sep, cond = rule.partition("@")
                if sep:
                    vc, thr, mask, bad = T.parse_condition(cond)
                    kinds.append((kind.strip(), ap, (0, vc, bad, 0, thr, mask, rule)))
        exc = sum(EXCEPT.get(x.strip(), 0) for x in t.get("except", "").split(";"))
        frm = [r for ty, r, role in members if ty == "w" and role == "from"]
        to = [r for ty, r, role in members if ty == "w" and role == "to"]
        vn = [r for ty, r, role in members if ty == "n" and role == "via"]
        vw = [r for ty, r, role in members if ty == "w" and role == "via"]
        if len(frm) != 1 or len(to) != 1 or len(vn) + (1 if vw else 0) != 1 or not kinds:
            st["skipped_malformed"] += 1
            continue
        ways = frm + vw + to
        for kind, ap, rule in kinds:
            if not kind.startswith(("no_", "only_")):
                st["skipped_malformed"] += 1
                continue
            uturn = kind.endswith("u_turn") and frm == to
            seqs = []

            def rec(seq, i):
                if i == len(ways) - 1:
                    seqs.append(tuple(seq))
                    return
                last = seq[-1]
                for e in byway.get(ways[i + 1], ()):
                    if src[e] == tgt[last]:
                        rec(seq + [e], i + 1)
                if 0 < i and len(seq) < 64:
                    for e in byway.get(ways[i], ()):
                        if src[e] == tgt[last] and tgt[e] != src[last]:
                            rec(seq + [e], i)
            for e0 in byway.get(ways[0], ()):
                if not vn or ref[tgt[e0]] == vn[0]:
                    rec([e0], 0)
            if uturn:
                seqs = [s for s in seqs if tgt[s[-1]] == src[s[0]]]
            if not seqs:
                st["skipped_way_not_in_graph" if any(w not in byway for w in ways) else "skipped_no_edge_path"] += 1
                continue
            if kind.startswith("only_"):  # ban every other way out of the prefix's last edge
                allowed = defaultdict(set)
                for s in seqs:
                    allowed[s[:-1]].add(s[-1])
                seqs = [p + (e,) for p, al in allowed.items()
                        for e in range(g.fwd_first[tgt[p[-1]]], g.fwd_first[tgt[p[-1]] + 1]) if e not in al]
            for s in seqs:
                if 2 <= len(s) <= 255:
                    out.add((s, ap, exc, rule))
            st["resolved"] += 1
    return sorted(out, key=lambda r: (r[0], r[1], r[2], repr(r[3]))), st
