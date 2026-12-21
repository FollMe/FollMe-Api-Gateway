#!/usr/bin/env bash
# Pings each FollMe service directly every few minutes until the run's time
# is up. Services are pinged directly, not through the gateway: a request
# from one Render service to another often can't wake a sleeping free
# service (Render answers 429), while a request from outside wakes it.
set -uo pipefail

DURATION_MIN="${DURATION_MIN:-345}"   # how long this run keeps pinging
INTERVAL_SEC="${INTERVAL_SEC:-540}"   # 9 min, under Render's 15 min idle limit
WAKE_LIMIT_SEC="${WAKE_LIMIT_SEC:-240}" # how long to keep retrying a sleeping service

TARGETS=(
  "main|https://follme-main-service.onrender.com/api/health"
  # Every comment-service route needs the gateway's internal token, so a
  # direct call gets 403. That reply still comes from the app, so it is awake.
  "comment|https://follme-comment-service-p08x.onrender.com/api/fortune/day"
  "gateway|https://follme-gateway-api-l4wl.onrender.com/api/health"
)

# Any answer from the app itself counts as awake. 429 and 5xx come from
# Render's edge while the service sleeps or starts, 000 is a timeout.
is_awake() {
  local code="$1"
  [[ "$code" =~ ^[234][0-9][0-9]$ && "$code" != "429" ]]
}

ping_one() {
  local name="$1" url="$2" start code
  start=$(date +%s)
  while true; do
    code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 60 -A "follme-keep-awake" "$url" || true)
    if is_awake "$code"; then
      echo "$(date -u +%H:%M:%S) $name $code ($(( $(date +%s) - start ))s)"
      return 0
    fi
    if (( $(date +%s) - start >= WAKE_LIMIT_SEC )); then
      echo "::warning::$name still not awake after ${WAKE_LIMIT_SEC}s (last status $code)"
      return 1
    fi
    sleep 15
  done
}

end=$(( $(date +%s) + DURATION_MIN * 60 ))
failed_rounds=0
round=0
while (( $(date +%s) < end )); do
  round=$((round + 1))
  round_start=$(date +%s)
  echo "::group::Round $round"
  ok=1
  for t in "${TARGETS[@]}"; do
    ping_one "${t%%|*}" "${t#*|}" || ok=0
  done
  echo "::endgroup::"
  (( ok )) || failed_rounds=$((failed_rounds + 1))
  next=$(( round_start + INTERVAL_SEC ))
  (( next >= end )) && break
  now=$(date +%s)
  (( next > now )) && sleep $(( next - now ))
done

echo "Rounds: $round, rounds with a service that didn't answer: $failed_rounds"
echo "Rounds: $round, failed: $failed_rounds" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
# Fail (one email) only if a service stayed down in several rounds.
(( failed_rounds < 3 ))
