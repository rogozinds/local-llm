#!/usr/bin/env bash
# Lifecycle helper for the AWS-hosted Qwen4 llama-server.
# Reads instance_id and region automatically from `infra/tofu` outputs
# (or override via INSTANCE_ID, AWS_REGION, AWS_PROFILE, LOCAL_PORT).
#
# Commands:
#   up       Start instance (if stopped), wait for SSM, open local port-forward tunnel
#   start    Start the EC2 instance and wait until running
#   stop     Stop the EC2 instance ($0/hr compute while stopped)
#   status   Show EC2 state and local tunnel health
#   tunnel   Open AWS SSM port forwarding (127.0.0.1:${LOCAL_PORT} -> remote 8080)
#   shell    Open interactive AWS SSM shell on the EC2 host
#   logs     Tail llama-server container logs via SSM

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOFU_DIR="${TOFU_DIR:-${SCRIPT_DIR}/../tofu}"
LOCAL_PORT="${LOCAL_PORT:-6969}"
REMOTE_PORT="${REMOTE_PORT:-8080}"

load_tofu_outputs() {
  if [ -z "${INSTANCE_ID:-}" ] && command -v tofu >/dev/null 2>&1 && [ -d "${TOFU_DIR}" ]; then
    INSTANCE_ID="$(tofu -chdir="${TOFU_DIR}" output -raw instance_id 2>/dev/null || true)"
  fi
  if [ -z "${AWS_REGION:-}" ] && command -v tofu >/dev/null 2>&1 && [ -d "${TOFU_DIR}" ]; then
    AWS_REGION="$(tofu -chdir="${TOFU_DIR}" output -raw aws_region 2>/dev/null || true)"
  fi
  if [ -z "${AWS_PROFILE:-}" ] && command -v tofu >/dev/null 2>&1 && [ -d "${TOFU_DIR}" ]; then
    AWS_PROFILE="$(tofu -chdir="${TOFU_DIR}" output -raw aws_profile 2>/dev/null || true)"
  fi

  if [ -z "${INSTANCE_ID:-}" ] || [ -z "${AWS_REGION:-}" ]; then
    echo "ERROR: Could not resolve INSTANCE_ID / AWS_REGION from ${TOFU_DIR}." >&2
    echo "Run 'tofu apply' in ${TOFU_DIR} first, or export INSTANCE_ID and AWS_REGION." >&2
    exit 1
  fi
}

aws_cmd() {
  local args=(--region "${AWS_REGION}")
  if [ -n "${AWS_PROFILE:-}" ]; then
    args+=(--profile "${AWS_PROFILE}")
  fi
  aws "${args[@]}" "$@"
}

instance_state() {
  aws_cmd ec2 describe-instances \
    --instance-ids "${INSTANCE_ID}" \
    --query 'Reservations[0].Instances[0].State.Name' \
    --output text
}

cmd_start() {
  load_tofu_outputs
  local state
  state="$(instance_state)"
  echo "Instance ${INSTANCE_ID} (${AWS_REGION}) is currently: ${state}"
  if [ "${state}" != "running" ]; then
    echo "Starting instance..."
    aws_cmd ec2 start-instances --instance-ids "${INSTANCE_ID}" >/dev/null
    aws_cmd ec2 wait instance-running --instance-ids "${INSTANCE_ID}"
    echo "Instance is running. Waiting for SSM Agent to come online..."
    for _ in $(seq 1 30); do
      local ping
      ping="$(aws_cmd ssm describe-instance-information \
        --filters "Key=InstanceIds,Values=${INSTANCE_ID}" \
        --query 'InstanceInformationList[0].PingStatus' \
        --output text 2>/dev/null || echo "None")"
      if [ "${ping}" = "Online" ]; then
        echo "SSM Agent is Online."
        return 0
      fi
      sleep 3
    done
    echo "WARNING: SSM Agent not Online yet; retry tunnel in ~15 seconds." >&2
  fi
}

cmd_stop() {
  load_tofu_outputs
  echo "Stopping ${INSTANCE_ID} (${AWS_REGION})..."
  aws_cmd ec2 stop-instances --instance-ids "${INSTANCE_ID}" >/dev/null
  aws_cmd ec2 wait instance-stopped --instance-ids "${INSTANCE_ID}"
  echo "Instance stopped (\$0/hr compute)."
}

cmd_status() {
  load_tofu_outputs
  local state
  state="$(instance_state)"
  echo "Instance : ${INSTANCE_ID} (${AWS_REGION})"
  echo "EC2 State: ${state}"
  if curl -sf "http://127.0.0.1:${LOCAL_PORT}/health" >/dev/null 2>&1; then
    echo "Tunnel   : UP (http://127.0.0.1:${LOCAL_PORT})"
    echo "Models   : $(curl -sf "http://127.0.0.1:${LOCAL_PORT}/v1/models")"
  else
    echo "Tunnel   : DOWN (nothing listening on 127.0.0.1:${LOCAL_PORT})"
  fi
}

cmd_tunnel() {
  load_tofu_outputs
  echo "Forwarding http://127.0.0.1:${LOCAL_PORT} -> ${INSTANCE_ID}:${REMOTE_PORT} via AWS SSM"
  echo "Keep this terminal open while using Pi or other local clients (Ctrl+C to close tunnel)."
  aws_cmd ssm start-session \
    --target "${INSTANCE_ID}" \
    --document-name AWS-StartPortForwardingSession \
    --parameters "{\"portNumber\":[\"${REMOTE_PORT}\"],\"localPortNumber\":[\"${LOCAL_PORT}\"]}"
}

cmd_shell() {
  load_tofu_outputs
  aws_cmd ssm start-session --target "${INSTANCE_ID}"
}

cmd_logs() {
  load_tofu_outputs
  aws_cmd ssm start-session \
    --target "${INSTANCE_ID}" \
    --document-name AWS-StartInteractiveCommand \
    --parameters '{"command":["sudo docker logs -f --tail 100 qwen4-llama-server"]}'
}

cmd_up() {
  cmd_start
  cmd_tunnel
}

case "${1:-}" in
  up)     cmd_up ;;
  start)  cmd_start ;;
  stop)   cmd_stop ;;
  status) cmd_status ;;
  tunnel) cmd_tunnel ;;
  shell)  cmd_shell ;;
  logs)   cmd_logs ;;
  *)
    echo "Usage: $0 {up|start|stop|status|tunnel|shell|logs}" >&2
    exit 1
    ;;
esac
