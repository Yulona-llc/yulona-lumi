#!/usr/bin/env bash
# Run an SSM Command document on the Yulona VM from a GitHub Actions job and fail the job if the command fails.
#   ssm-run.sh <document-name> <instance-id> key=value [key=value ...]
# Needs AWS credentials in the environment (aws-actions/configure-aws-credentials with the OIDC deploy role),
# plus aws CLI and jq (both preinstalled on GitHub-hosted ubuntu runners).
# Never pass secrets as key=value: SSM stores command parameters in its history. Use the S3 hand-over instead.
set -euo pipefail

doc="${1:?document name}"; instance="${2:?instance id}"; shift 2
[ "$#" -gt 0 ] || { echo "usage: $0 <document> <instance-id> key=value ..." >&2; exit 2; }

params="$(jq -cn '$ARGS.positional | map(capture("^(?<k>[^=]+)=(?<v>.*)$") | {(.k): [.v]}) | add' --args "$@")"
comment="gha ${GITHUB_REPOSITORY:-local}@${GITHUB_SHA:-local} run ${GITHUB_RUN_ID:-0}"

cid="$(aws ssm send-command \
  --document-name "$doc" \
  --instance-ids "$instance" \
  --parameters "$params" \
  --comment "${comment:0:100}" \
  --timeout-seconds 600 \
  --query Command.CommandId --output text)"
echo "SSM command $cid sent to $instance ($doc)"

deadline=$((SECONDS + 1800))
status=Pending
while (( SECONDS < deadline )); do
  sleep 6
  status="$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$instance" \
    --query Status --output text 2>/dev/null || echo Pending)"
  case "$status" in
    Pending|InProgress|Delayed) ;;
    *) break ;;
  esac
done

out="$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$instance" \
  --query '{o:StandardOutputContent,e:StandardErrorContent}' --output json 2>/dev/null || echo '{}')"
echo "---- stdout (last 24000 chars) ----"; jq -r '.o // ""' <<<"$out"
echo "---- stderr ----"; jq -r '.e // ""' <<<"$out"

if [ "$status" != "Success" ]; then
  echo "SSM command finished with status: $status" >&2
  exit 1
fi
echo "SSM command succeeded"
