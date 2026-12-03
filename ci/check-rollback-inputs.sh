#!/usr/bin/env bash
# Local-only checks for orders-rollback.pipeline.yml. Makes no Azure call and changes nothing.
# Inputs (environment, never pasted into the script text):
#   MODE                    preview | execute
#   BUILD_SOURCEVERSION     commit this run checked out ($(Build.SourceVersion))
#   CONTROL_SOURCE_COMMIT   the pipeline-code commit the operator meant to run (40 hex)
#   RELEASE_SOURCE_COMMIT   the commit the selected release pair was built from (40 hex)
#   REVIEW_APPROVERS        named reviewers for the manual gate (execute only)
#   ROLLBACK_APPROVAL_REF   the typed reference passed to deploy.sh rollback (execute only)
set -euo pipefail
die() { echo "STOP: $*" >&2; exit 1; }
hex40='^[0-9a-f]{40}$'

[ "${MODE:-}" = preview ] || [ "${MODE:-}" = execute ] || die "MODE must be preview or execute"
[[ "${CONTROL_SOURCE_COMMIT:-}" =~ $hex40 ]] || die "controlSourceCommit must be a full lowercase 40-character commit id"
[[ "${RELEASE_SOURCE_COMMIT:-}" =~ $hex40 ]] || die "releaseSourceCommit must be a full lowercase 40-character commit id (it has no default here)"
[ "${BUILD_SOURCEVERSION:-}" = "$CONTROL_SOURCE_COMMIT" ] \
  || die "this run checked out ${BUILD_SOURCEVERSION:-unknown}, not controlSourceCommit; queue the run with --commit-id $CONTROL_SOURCE_COMMIT"

if [ "$MODE" = execute ]; then
  [[ "${REVIEW_APPROVERS:-}" =~ [^[:space:]] ]] || die "execute needs named rollbackApprovers"
  [[ "${ROLLBACK_APPROVAL_REF:-}" =~ ^[A-Za-z0-9._:/#-]{3,80}$ ]] \
    || die "rollbackApprovalReference must be 3-80 characters from A-Z a-z 0-9 . _ : / # -"
fi
echo "ROLLBACK_INPUTS_OK mode=$MODE control=$CONTROL_SOURCE_COMMIT release=$RELEASE_SOURCE_COMMIT"
