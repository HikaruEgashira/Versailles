#!/bin/sh
# Prints the tests that started and did not finish, from the files `swift test --event-stream-output-path` writes,
# 20 lines at most. Only the identifier of each test is printed, made of the names in the source. The messages in
# the files are not: they carry display names and argument values.
for file; do
    # A Mac of our own may still hold the temporary folder of an older run, from before this checkout.
    [ -f "$file" ] && ! [ "$file" -ot .git/HEAD ] && cat "$file"
done | awk '
    !match($0, /"testID":"[^"]*"/) { next }
    { id = substr($0, RSTART + 10, RLENGTH - 11); gsub(/\\/, "", id) }
    index(id, "(") == 0 { next } # A suite.
    /"kind":"testStarted"/ { if (!(id in open)) order[++started] = id; open[id] = 1 }
    /"kind":"(testEnded|testSkipped|testCancelled)"/ { open[id] = 0 }
    END {
        for (i = 1; i <= started; i++) if (open[order[i]]) left[++count] = order[i]
        if (!count) exit
        printf "::error::%d tests started and did not finish. With a limit of tests at once, some may only be waiting.\n", count
        for (i = 1; i <= count && i <= 19; i++) print "  " left[i]
    }'
