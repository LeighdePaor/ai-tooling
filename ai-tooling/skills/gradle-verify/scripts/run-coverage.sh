#!/bin/bash
set -uo pipefail

# Run coverage reporting (assumes tests already passed from run-tests.sh).
./gradlew jacocoTestReport --quiet >/dev/null 2>&1
COVERAGE_STATUS=$?

if [ $COVERAGE_STATUS -ne 0 ]; then
  echo "ERROR: Failed to generate coverage report"
  exit 1
fi

THRESHOLD=${COVERAGE_THRESHOLD:-90}

# The XML report is the machine-readable one (requires xml.required = true on the jacoco report
# block, in every module that should be measured). Scraping the HTML footer is fragile: any class
# whose markup doesn't match a regex — including JaCoCo's thousands-separated instruction counts —
# is silently dropped from the threshold check and counted as covered.
reports=$(find . -name "jacocoTestReport.xml" -path "*/reports/jacoco/*" 2>/dev/null)

if [ -z "$reports" ]; then
  echo "ERROR: no jacocoTestReport.xml found under this project — is the JaCoCo plugin applied?"
  exit 1
fi

# Emits one "<class-name>\t<pct>" line per class with instructions to cover, or a
# PARSE-ERROR line the caller turns into a failure. Percentage is floored, matching
# JaCoCo's own display rounding.
report=$(python3 - "$reports" <<'PY'
import sys
import xml.etree.ElementTree as ET

paths = sys.argv[1].splitlines()
for path in paths:
    try:
        root = ET.parse(path).getroot()
    except ET.ParseError as e:
        print(f"PARSE-ERROR\tcould not parse {path}: {e}")
        continue

    for cls in root.iter("class"):
        name = cls.get("name") or ""
        simple = name.rsplit("/", 1)[-1]
        counter = next((c for c in cls.findall("counter") if c.get("type") == "INSTRUCTION"), None)
        if counter is None:
            # No instructions (marker interface, annotation) — nothing to cover.
            continue
        try:
            missed = int(counter.get("missed"))
            covered = int(counter.get("covered"))
        except (TypeError, ValueError):
            print(f"PARSE-ERROR\tunreadable INSTRUCTION counter on {name}")
            continue
        total = missed + covered
        if total == 0:
            continue
        print(f"{simple}\t{covered * 100 // total}")
PY
)

parse_errors=$(printf '%s\n' "$report" | grep '^PARSE-ERROR' || true)
if [ -n "$parse_errors" ]; then
  echo "COVERAGE: FAILED (unparseable coverage data)"
  printf '%s\n' "$parse_errors" | sed 's/^PARSE-ERROR\t/  /'
  exit 2
fi

low_coverage=""
low_count=0
total_count=0

while IFS=$'\t' read -r class_name pct; do
  [ -z "$class_name" ] && continue
  total_count=$((total_count + 1))
  if [ "$pct" -lt "$THRESHOLD" ]; then
    low_coverage="${low_coverage}$(printf "%-45s %3d%%" "$class_name" "$pct")"$'\n'
    low_count=$((low_count + 1))
  fi
done <<< "$report"

if [ "$total_count" -eq 0 ]; then
  echo "COVERAGE: FAILED (no classes found — nothing was measured)"
  exit 2
fi

if [ $low_count -gt 0 ]; then
  echo "COVERAGE: FAILED ($low_count of $total_count classes)"
  echo "$low_coverage" | sort -t% -k1.47 -n
  exit 2
else
  echo "COVERAGE: SUCCESS ($total_count classes >= ${THRESHOLD}%)"
fi
