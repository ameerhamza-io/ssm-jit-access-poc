#!/usr/bin/env bash
# Create/update or delete a Systems Manager JIT policy document
# (AutoApprovalPolicy / ManualApprovalPolicy) with the AWS CLI.
#
# Usage:
#   DOC_CONTENT="<yaml>" jit-document.sh apply  <name> <document-type> <region>
#                        jit-document.sh delete <name> <document-type> <region>
set -euo pipefail

action="${1:?action (apply|delete) required}"
name="${2:?document name required}"
doc_type="${3:?document type required}"
region="${4:?region required}"

exists() {
  aws ssm describe-document --name "$name" --region "$region" >/dev/null 2>&1
}

case "$action" in
  apply)
    : "${DOC_CONTENT:?DOC_CONTENT environment variable is empty}"
    tmp="$(mktemp)"
    trap 'rm -f "$tmp"' EXIT
    printf '%s\n' "$DOC_CONTENT" >"$tmp"

    if exists; then
      echo "[jit-document] Updating $doc_type document '$name' in $region"
      set +e
      out="$(aws ssm update-document --name "$name" --content "file://$tmp" \
        --document-format YAML --document-version '$LATEST' --region "$region" \
        --query 'DocumentDescription.DocumentVersion' --output text 2>&1)"
      rc=$?
      set -e
      if [[ $rc -ne 0 ]]; then
        if grep -q "DuplicateDocumentContent" <<<"$out"; then
          echo "[jit-document] Content unchanged."
          exit 0
        fi
        echo "$out" >&2
        exit $rc
      fi
      aws ssm update-document-default-version --name "$name" \
        --document-version "$out" --region "$region" >/dev/null
      echo "[jit-document] Default version is now $out"
    else
      echo "[jit-document] Creating $doc_type document '$name' in $region"
      aws ssm create-document --name "$name" --document-type "$doc_type" \
        --document-format YAML --content "file://$tmp" --region "$region" \
        --query 'DocumentDescription.[Name,Status]' --output text
    fi
    ;;
  delete)
    if exists; then
      echo "[jit-document] Deleting '$name' in $region"
      aws ssm delete-document --name "$name" --region "$region"
    else
      echo "[jit-document] '$name' not found - nothing to delete"
    fi
    ;;
  *)
    echo "Unknown action: $action" >&2
    exit 2
    ;;
esac
