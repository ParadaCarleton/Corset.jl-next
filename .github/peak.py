"""Run COMMAND; print peak RSS of its largest process and add it to the GitHub job summary.

Usage: python3 .github/peak.py LABEL COMMAND...
"""

import os
import resource
import subprocess
import sys

label, *command = sys.argv[1:]
code = subprocess.call(command)
# Linux reports ru_maxrss in KiB: largest single process among waited descendants.
peak_gib = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss / 2**20
line = f"{label}: peak RSS {peak_gib:.2f} GiB (largest process), exit {code}"
print(line, file=sys.stderr, flush=True)
with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
    summary.write(line + "\n\n")
sys.exit(code)
