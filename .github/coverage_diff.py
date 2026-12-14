"""Compare blind spots of two JSON reports by cause and method name; print sites only fixed tree has, with source line."""
import collections
import json
import pathlib
import re
import sys

NAME = re.compile(r'^\s*(?:function\s+)?(?:\(\s*)?([^\s(]+)')

def spots(report_path: str, tree: str) -> dict:
    report = json.loads(pathlib.Path(report_path).read_text())
    found = collections.defaultdict(list)
    for spot in report['coverage']['blind_spots']:
        path = pathlib.Path(tree) / pathlib.Path(spot['file']).relative_to('src')
        line = path.read_text().split('\n')[spot['line'] - 1]
        match = NAME.match(line)
        found[(spot['cause'], spot['file'], match[1] if match else line)].append(line.strip())
    return found

before, after = spots(sys.argv[1], sys.argv[2]), spots(sys.argv[3], sys.argv[4])
for label, keys in (('ONLY-FIXED', after.keys() - before.keys()), ('ONLY-ORIGINAL', before.keys() - after.keys())):
    by_cause = collections.Counter(key[0] for key in keys)
    print(label, sum(len((after if label == 'ONLY-FIXED' else before)[key]) for key in keys), dict(by_cause))
for key in sorted(after.keys() - before.keys()):
    for line in after[key]:
        print('FIXED', key[0], key[1], line[:260])
for key in sorted(before.keys() - after.keys()):
    for line in before[key]:
        print('ORIGINAL', key[0], key[1], line[:260])
