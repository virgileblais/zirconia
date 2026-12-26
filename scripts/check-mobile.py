"""Run the simulator suite and reproduce any individual failures in a fresh runner."""

import json
from pathlib import Path
import re
import subprocess
import tempfile


def run(bundle, tests=()):
    options = ["-collect-test-diagnostics", "never", "-resultBundlePath", str(bundle)]
    options.extend(f"-only-testing:{test}" for test in tests)
    outcome = subprocess.run(["make", "test-ios", "IOS_TEST_FILTER=" + " ".join(options)])
    summary = json.loads(
        subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)]
        )
    )
    print(
        f"{bundle.name}: {summary['passedTests']} passed, "
        f"{summary['failedTests']} failed, {summary['skippedTests']} skipped",
        flush=True,
    )
    completed = summary["passedTests"] + summary["failedTests"]
    if not completed or summary["skippedTests"] or completed != summary["totalTestCount"]:
        raise SystemExit("The simulator did not exercise every requested workflow.")
    if outcome.returncode and not summary["failedTests"]:
        raise SystemExit(outcome.returncode)
    return summary


def failed_tests(summary):
    tests = set()
    for failure in summary["testFailures"]:
        identifier = failure["testIdentifierString"].removesuffix("()")
        name = f"{failure['targetName']}/{identifier}"
        # Only pass XCTest class and method names to make.
        if not re.fullmatch(r"Zirconia(?:UI|Input)Tests/\w+/test\w+", name):
            raise SystemExit(f"Unexpected test name {name!r}")
        tests.add(name)
    if len(tests) != summary["failedTests"]:
        raise SystemExit("The test runner did not identify all failed tests.")
    return sorted(tests)


def main():
    Path("build").mkdir(exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="mobile-", dir="build"))
    results = directory.resolve().relative_to(Path.cwd().resolve())
    first = run(results / "suite.xcresult")
    if first["failedTests"]:
        # XCTest can restart its process after an assertion without performing
        # an in-process repetition. Keep both result bundles for diagnosis.
        tests = failed_tests(first)
        print("Repeating in a fresh test runner", *tests, sep="\n", flush=True)
        retry = run(results / "retest.xcresult", tests)
        if retry["failedTests"] or retry["passedTests"] != len(tests) or retry["result"] != "Passed":
            raise SystemExit("At least one workflow could not be verified on the second run.")
    elif first["result"] != "Passed":
        raise SystemExit("The simulator test session did not complete.")


if __name__ == "__main__":
    main()
