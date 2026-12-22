---
name: gradle-verify
description: "Run a Gradle build and test suite with all noisy output suppressed, emitting a terse BUILD: SUCCESS|FAILED sentinel plus one line per real test failure (and optionally a COVERAGE: SUCCESS|FAILED summary from JaCoCo). Use after implementing a change in a Gradle/JVM project, instead of running `./gradlew build` directly, to avoid burning context on build logs."
type: user-invocable
---

# description

A full `./gradlew build` on a non-trivial project can run to thousands of lines of console output.
An agent that runs it directly either burns its context window reading that, or — worse — never
reads to the end and misses a failure. This skill runs the build quietly and parses the JUnit XML /
JaCoCo XML result files Gradle already produces — the structured, machine-readable output — instead
of the console log, and prints only what an agent needs to act on.

Works on any Gradle project, single- or multi-module — it discovers test-result and coverage XML
under `**/build/`, it isn't wired to one module name.

# contract

- `scripts/run-tests.sh`: runs `./gradlew clean build --quiet`, then scans every
  `*/build/test-results/{test,integrationTest}/*.xml` it finds. Prints `BUILD: SUCCESS` or
  `BUILD: FAILED` followed by one `ClassName.testName: message` line per failure, pulled from the
  XML. Exits non-zero on any failure — never treat textual `FAILED` as success, check the exit code.
- `scripts/run-coverage.sh`: runs `./gradlew jacocoTestReport --quiet`, then scans every
  `jacocoTestReport.xml` under `**/reports/jacoco/` it finds. Prints
  `COVERAGE: SUCCESS (n classes >= T%)` or `COVERAGE: FAILED (k of n classes)` plus a
  `ClassName   pct%` line per class under threshold. Threshold defaults to 90, override with
  `COVERAGE_THRESHOLD=<n>`.
- Coverage only — it assumes test output already exists (run tests first) and doesn't re-run tests
  itself.

# usage

Copy both scripts into the target project once (e.g. its own `scripts/` or `.claude/scripts/`
directory) and run them from the project root — they have no dependency on this repo at runtime,
only on `./gradlew` existing in the cwd:

```bash
bash scripts/run-tests.sh
bash scripts/run-coverage.sh
```

An implementer agent should loop: run, read the terse output, fix, re-run — until both report
SUCCESS. Never paste raw `./gradlew build` output into context when this skill applies.

# gotchas

- Needs the JaCoCo Gradle plugin applied, with `xml.required = true` on its report block, in every
  module that should be measured — `run-coverage.sh` can't find report XML a module never produced.
  A module missing the plugin silently drops out of the count rather than failing loudly, so verify
  the class count in the `SUCCESS (n classes ...)` line looks right for the project, not just that
  it's green.
- `run-coverage.sh` parses the XML report, not the HTML one — the HTML footer's thousands-separated
  instruction counts don't parse reliably and silently count as covered when they fail to.

# attribution

This skill credits [@squirer](https://github.com/squirer) as originator/contributor. Profile: https://github.com/squirer.
