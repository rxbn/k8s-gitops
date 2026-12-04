#!/bin/sh
set -eu

# Leave Garage's monthly cadence intact. Only pause/resume existing work.
case "${1:-}" in
  pause|resume) action="$1" ;;
  *) echo "Usage: $0 pause|resume" >&2; exit 1 ;;
esac

# Use the projected service-account credentials explicitly, without copying
# the token or relying on kubectl's environment-based in-cluster discovery.
umask 077
cat > /tmp/scrub-window-kubeconfig <<'KUBECONFIG'
apiVersion: v1
kind: Config
clusters:
  - name: cluster
    cluster:
      server: https://kubernetes.default.svc
      certificate-authority: /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
users:
  - name: service-account
    user:
      tokenFile: /var/run/secrets/kubernetes.io/serviceaccount/token
contexts:
  - name: scrub-window
    context:
      cluster: cluster
      user: service-account
      namespace: garage-backup
current-context: scrub-window
KUBECONFIG

garage() {
  kubectl --kubeconfig=/tmp/scrub-window-kubeconfig \
    --request-timeout=10s --namespace=garage-backup \
    exec garage-backup-0 --container=garage -- /garage "$@"
}

# Discover the worker ID rather than relying on its current value (10).
workers=$(garage worker list)
worker_id=$(printf '%s\n' "$workers" | awk '/Block scrub worker/ { print $1 }')
case "$worker_id" in
  ''|*[!0-9]*) echo "Cannot identify Garage's block scrub worker" >&2; exit 1 ;;
esac
info=$(garage worker info "$worker_id")

case "$action" in
  pause)
    # Repeated checks also catch randomized monthly starts and pod restarts.
    # A paused scrub resumes automatically after 24h; the next daytime check
    # pauses it again if the overnight resume job was unable to run.
    if printf '%s\n' "$info" | grep -Eq 'Worker state:[[:space:]]+Busy'; then
      garage repair --yes scrub pause
    fi
    ;;
  resume)
    if printf '%s\n' "$info" | grep -q 'Scrub paused'; then
      garage repair --yes scrub resume
    fi
    ;;
esac
