#!/usr/bin/env bash
# Drift check: does the real environment still match the Terraform code and state?
#
#   drift_check.sh <terraform-dir> <report.md>
#
# Exit code: 0 = no drift, 2 = drift (something differs), 1 = the plan itself failed.
# Runs read-only: no lock is taken and nothing is applied.
set -uo pipefail

dir="${1:?terraform directory}"
out="${2:?report file}"
out="$(realpath -m "$out")"

cd "$dir"
mkdir -p build
terraform plan -input=false -lock=false -no-color -detailed-exitcode -out=drift.tfplan > plan.log 2>&1
rc=$?

{
  echo "## Drift check (terraform plan)"
  echo
  case "$rc" in
    0)
      echo "**No drift.** The environment matches the code and the state."
      ;;
    2)
      echo "**Drift detected.** The real environment differs from the code:"
      echo
      terraform show -json drift.tfplan 2>/dev/null | jq -r '
        .resource_changes[]
        | select(.change.actions != ["no-op"] and .change.actions != ["read"])
        | "- `\(.address)`: \(.change.actions | join(", "))"'
      echo
      echo "Either someone changed the environment by hand (fix: apply, or revert the change),"
      echo "or the code changed and Pipeline 1 has not applied it yet."
      ;;
    *)
      echo "**The plan failed**, so drift could not be checked. Last lines of the log:"
      echo
      echo '```'
      tail -n 30 plan.log
      echo '```'
      ;;
  esac
} > "$out"

exit "$rc"
