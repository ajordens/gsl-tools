#!/bin/bash
# Run focused gsl-rebase update and gsl-tidy cleanup behavior suites.

set -euo pipefail

root=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
"$root/tests/gsl-rebase-update.test.sh"
"$root/tests/gsl-tidy-cleanup.test.sh"
