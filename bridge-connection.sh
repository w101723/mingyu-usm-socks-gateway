#!/bin/sh
set -eu

# Each local TCP client gets one SSH session channel, but all channels reuse
# the single ControlMaster transport maintained by autossh.
# If the master is temporarily reconnecting, wait briefly before failing.
i=0
while [ "$i" -lt 15 ]; do
    if [ -S "$CONTROL_PATH" ]; then
        # shellcheck disable=SC2086
        if ssh -S "$CONTROL_PATH" -O check $TARGET_IDENTITY_ARGS -p "$TARGET_PORT" "$TARGET_USER@$TARGET_HOST" >/dev/null 2>&1; then
            break
        fi
    fi
    i=$((i + 1))
    sleep 1
done

if [ ! -S "$CONTROL_PATH" ]; then
    exit 111
fi

# No -L/-D/direct-tcpip is used here. This is a normal SSH exec/session channel.
# shellcheck disable=SC2086
exec ssh -T \
    -S "$CONTROL_PATH" \
    -o ControlMaster=no \
    -o ControlPath="$CONTROL_PATH" \
    -o ConnectTimeout="$SSH_CONNECT_TIMEOUT" \
    -o StrictHostKeyChecking="$SSH_STRICT_HOST_KEY_CHECKING" \
    -o UserKnownHostsFile="$KNOWN_HOSTS_FILE" \
    $TARGET_IDENTITY_ARGS \
    -p "$TARGET_PORT" \
    "$TARGET_USER@$TARGET_HOST" \
    exec nc "$REMOTE_SOCKS_HOST" "$REMOTE_SOCKS_PORT"
