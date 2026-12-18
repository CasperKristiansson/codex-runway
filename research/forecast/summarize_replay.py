"""Summarize the anonymized rows produced by replay.sh, including non-overlapping targets."""
import argparse
import json
from collections import defaultdict
from pathlib import Path
from analyze import HOUR, metrics


def summarize(rows, minimum_coverage=0.8):
    grouped = defaultdict(list)
    for row in rows:
        if row['coverage'] >= minimum_coverage:
            grouped[row['hours']].append(row)
    summary = {}
    for horizon, sample in sorted(grouped.items()):
        disjoint, last = [], None
        for row in sorted(sample, key=lambda r: r['origin']):
            if last is None or row['origin'] - last >= horizon * HOUR:
                disjoint.append(row)
                last = row['origin']
        summary[horizon] = {
            label: {m: metrics([(r['observed'], r[m]) for r in group if m in r])
                    for m in ['clock', 'blend', 'paceOnly', 'adaptive']}
            for label, group in [('all', sample), ('disjoint', disjoint)]}
    return summary


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('rows', type=Path)
    parser.add_argument('--minimum-coverage', type=float, default=0.8)
    args = parser.parse_args()
    print(json.dumps(summarize(json.loads(args.rows.read_text()), args.minimum_coverage), indent=2))
