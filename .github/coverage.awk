# Line coverage of lcov.info: line counts once per file, covered when any record hits it; exit 1 below 100%.
BEGIN { FS = "[:,]" }
/^SF:/ { file = substr($0, 4) }
/^DA:/ {
    key = file ":" $2
    if (!(key in hits)) { order[count++] = key; hits[key] = 0 }
    if ($3 + 0 > 0) hits[key] = 1
}
END {
    for (i = 0; i < count; i++) if (!hits[order[i]]) { missed++; print "uncovered:", order[i] }
    printf "lines: %d of %d covered\n", count - missed, count
    exit (missed > 0)
}
