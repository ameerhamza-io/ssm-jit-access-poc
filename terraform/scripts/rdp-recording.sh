#!/usr/bin/env bash
# Configure or remove Fleet Manager / JIT RDP connection recording preferences.
#
# Usage:
#   rdp-recording.sh apply  <region> <bucket> <bucket-owner-account-id> <kms-key-arn>
#   rdp-recording.sh delete <region>
set -euo pipefail

action="${1:?action (apply|delete) required}"
region="${2:?region required}"

case "$action" in
  apply)
    bucket="${3:?bucket required}"
    owner="${4:?bucket owner required}"
    kms_arn="${5:?kms key arn required}"
    prefs=$(printf '{"KMSKeyArn":"%s","RecordingDestinations":{"S3Buckets":[{"BucketName":"%s","BucketOwner":"%s"}]}}' \
      "$kms_arn" "$bucket" "$owner")
    echo "[rdp-recording] Enabling RDP recording to s3://$bucket in $region"
    aws ssm-guiconnect update-connection-recording-preferences \
      --connection-recording-preferences "$prefs" --region "$region" >/dev/null
    aws ssm-guiconnect get-connection-recording-preferences --region "$region"
    ;;
  delete)
    echo "[rdp-recording] Removing RDP recording preferences in $region"
    aws ssm-guiconnect delete-connection-recording-preferences --region "$region" >/dev/null 2>&1 \
      || echo "[rdp-recording] Nothing to delete (or already removed)"
    ;;
  *)
    echo "Unknown action: $action" >&2
    exit 2
    ;;
esac
