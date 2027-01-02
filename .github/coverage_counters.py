"""Stage Julia coverage counters for one test shard."""

from pathlib import Path
from shutil import copyfile
import sys


def stage_counters(source: Path, destination: Path, shard: int) -> None:
    """Copy counters with disjoint shard names and keep their relative paths."""
    for counter in source.rglob("*.jl.*.cov"):
        filename, pid = counter.stem.rsplit(".", 1)
        if not pid.isdecimal():
            continue
        relative = counter.relative_to(source)
        target = destination / relative.with_name(f"{filename}.{shard:06d}{pid}.cov")
        target.parent.mkdir(parents=True, exist_ok=True)
        copyfile(counter, target)


if __name__ == "__main__":
    source, destination, shard = sys.argv[1:]
    stage_counters(Path(source), Path(destination), int(shard))
