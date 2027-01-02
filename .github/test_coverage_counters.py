"""Regression tests for coverage counter staging."""

from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase

from coverage_counters import stage_counters


class CoverageCounterTests(TestCase):
    def test_overlapping_pid_names_stay_distinct(self) -> None:
        """Stage overlapping PIDs from two shards without overwriting counters."""
        with TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "src"
            nested = source / "Facts"
            nested.mkdir(parents=True)
            first = nested / "sample.jl.1234.cov"
            second = nested / "sample.jl.11234.cov"
            first.write_text("first shard")
            stage_counters(source, root / "staged", 0)

            first.write_text("second shard, PID 1234")
            second.write_text("second shard, PID 11234")
            stage_counters(source, root / "staged", 1)

            staged = root / "staged" / "Facts"
            self.assertEqual(
                {counter.name: counter.read_text() for counter in staged.iterdir()},
                {
                    "sample.jl.0000001234.cov": "first shard",
                    "sample.jl.0000011234.cov": "second shard, PID 1234",
                    "sample.jl.00000111234.cov": "second shard, PID 11234",
                },
            )
            self.assertEqual(first.read_text(), "second shard, PID 1234")
            self.assertEqual(second.read_text(), "second shard, PID 11234")
