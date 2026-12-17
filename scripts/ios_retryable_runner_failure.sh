#!/usr/bin/env bash
# Accept only the observed Xcode exit-65 infrastructure failure. Real failures
# remain red, even if another diagnostic in the same invocation looks retryable.
set -euo pipefail
[[ $# == 2 && $1 == 65 && -f $2 ]] || exit 1
log=$2
if grep -Eiq 'Test Case .* failed|Assertion Failure|XCTAssert|XCTFail|exceeded (the )?(maximum |test )?(execution )?time|Test (session )?timed out|\*\* BUILD FAILED \*\*|:[0-9]+:[0-9]+: error:' "$log"; then
    exit 1
fi
grep -Fq 'Simulator device failed to launch dev.kahen.TVNextUITests.xctrunner.' "$log" &&
    grep -Fq 'is unknown to FrontBoard' "$log" &&
    grep -Fq 'TVNextUITests-Runner encountered an error (Failed to install or launch the test runner.' "$log"
