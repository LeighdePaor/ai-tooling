#!/bin/bash
set -uo pipefail

# Run the full Gradle build, suppress all console noise — read the structured XML results instead
# of the build log, which can run to thousands of lines on a non-trivial project.
./gradlew clean build --quiet >/dev/null 2>&1
BUILD_STATUS=$?

# Discover test-result XML in any module — not wired to one module name.
find_results() {
  find . \( -path "*/build/test-results/test/*.xml" -o -path "*/build/test-results/integrationTest/*.xml" \) 2>/dev/null
}

total=0; fail=0
while IFS= read -r xml; do
  [ -f "$xml" ] || continue
  t=$(sed -n 's/.*tests="\([0-9]*\)".*/\1/p' "$xml" | head -1)
  f=$(sed -n 's/.*failures="\([0-9]*\)".*/\1/p' "$xml" | head -1)
  total=$((total + ${t:-0}))
  fail=$((fail + ${f:-0}))
done < <(find_results)

if [ $BUILD_STATUS -ne 0 ] || [ $fail -gt 0 ]; then
  echo "BUILD: FAILED"

  while IFS= read -r xml; do
    [ -f "$xml" ] || continue
    awk '
      BEGIN { RS = "<testcase" }
      NR > 1 {
        split($0, parts, ">")
        opening = parts[1]
        classname = ""; testname = ""
        if (match(opening, /classname="[^"]*"/)) classname = substr(opening, RSTART+11, RLENGTH-12)
        if (match(opening, /name="[^"]*"/)) testname = substr(opening, RSTART+6, RLENGTH-7)
        if (match($0, /<(failure|error)[^>]*>/)) {
          tag = substr($0, RSTART, RLENGTH)
          message = ""
          if (match(tag, /message="[^"]*"/)) {
            message = substr(tag, RSTART+9, RLENGTH-10)
            gsub(/&lt;/, "<", message)
            gsub(/&gt;/, ">", message)
            gsub(/org\.opentest4j\.AssertionFailedError: /, "", message)
          }
          print classname "." testname ": " message
        }
      }
    ' "$xml"
  done < <(find_results)

  # Non-zero exit so callers (and agents) can't read BUILD: FAILED as success.
  exit 1
else
  echo "BUILD: SUCCESS"
fi
