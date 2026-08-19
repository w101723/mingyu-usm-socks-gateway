#!/bin/sh
set -eu

: "${USM_HOST:=10.246.250.218}"
: "${USM_PORT:=60022}"
: "${USM_USER:=sunrs}"
: "${USM_KEY_SOURCE:=/keys/usm_key}"

: "${TARGET_HOST:=172.29.25.2}"
: "${TARGET_PORT:=22}"
: "${TARGET_USER:=root}"
: "${TARGET_KEY_SOURCE:=}"

: "${REMOTE_SOCKS_HOST:=127.0.0.1}"
: "${REMOTE_SOCKS_PORT:=8999}"

: "${LISTEN_ADDR:=0.0.0.0}"
: "${LISTEN_PORT:=8000}"

: "${SSH_ALIVE_INTERVAL:=30}"
: "${SSH_ALIVE_COUNT_MAX:=3}"
: "${SSH_CONNECT_TIMEOUT:=15}"
: "${SSH_STRICT_HOST_KEY_CHECKING:=accept-new}"
: "${CONTROL_PATH:=/run/usm-socks/master.sock}"
: "${KNOWN_HOSTS_FILE:=/data/known_hosts}"

mkdir -p /run/usm-socks /data
rm -f "$CONTROL_PATH"
touch "$KNOWN_HOSTS_FILE"
chmod 600 "$KNOWN_HOSTS_FILE"

if [ ! -r "$USM_KEY_SOURCE" ]; then
    echo "ERROR: USM key not found/readable: $USM_KEY_SOURCE" >&2
    exit 1
fi

# Copy the mounted key so OpenSSH always sees safe permissions, even on Docker Desktop.
cp "$USM_KEY_SOURCE" /run/usm-socks/usm_key
chmod 600 /run/usm-socks/usm_key

TARGET_IDENTITY_ARGS=""
if [ -n "$TARGET_KEY_SOURCE" ]; then
    if [ ! -r "$TARGET_KEY_SOURCE" ]; then
        echo "ERROR: TARGET_KEY_SOURCE is set but unreadable: $TARGET_KEY_SOURCE" >&2
        exit 1
    fi
    cp "$TARGET_KEY_SOURCE" /run/usm-socks/target_key
    chmod 600 /run/usm-socks/target_key
    TARGET_IDENTITY_ARGS="-i /run/usm-socks/target_key -o IdentitiesOnly=yes"
fi

PROXY_COMMAND="ssh -i /run/usm-socks/usm_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=${SSH_STRICT_HOST_KEY_CHECKING} -o UserKnownHostsFile=${KNOWN_HOSTS_FILE} -o ConnectTimeout=${SSH_CONNECT_TIMEOUT} -p ${USM_PORT} -q ${USM_USER}@${USM_HOST} usm-ProxyCommand-nc --target %h:%p"

export TARGET_HOST TARGET_PORT TARGET_USER REMOTE_SOCKS_HOST REMOTE_SOCKS_PORT
export CONTROL_PATH KNOWN_HOSTS_FILE SSH_STRICT_HOST_KEY_CHECKING SSH_CONNECT_TIMEOUT
export PROXY_COMMAND TARGET_IDENTITY_ARGS

# autossh monitors and recreates the SSH transport. OpenSSH keepalives detect dead paths.
export AUTOSSH_GATETIME=0
export AUTOSSH_POLL=30

# shellcheck disable=SC2086
autossh -M 0 -N \
    -o ControlMaster=yes \
    -o ControlPath="$CONTROL_PATH" \
    -o ControlPersist=no \
    -o ServerAliveInterval="$SSH_ALIVE_INTERVAL" \
    -o ServerAliveCountMax="$SSH_ALIVE_COUNT_MAX" \
    -o ConnectTimeout="$SSH_CONNECT_TIMEOUT" \
    -o StrictHostKeyChecking="$SSH_STRICT_HOST_KEY_CHECKING" \
    -o UserKnownHostsFile="$KNOWN_HOSTS_FILE" \
    -o "ProxyCommand=$PROXY_COMMAND" \
    $TARGET_IDENTITY_ARGS \
    -p "$TARGET_PORT" \
    "$TARGET_USER@$TARGET_HOST" &
AUTOSSH_PID=$!

cleanup() {
    kill "$SOCAT_PID" 2>/dev/null || true
    kill "$AUTOSSH_PID" 2>/dev/null || true
    rm -f "$CONTROL_PATH"
}
trap cleanup INT TERM EXIT

# Wait for the multiplexing socket. This avoids the first SOCKS request racing autossh startup.
i=0
while [ "$i" -lt 60 ]; do
    if [ -S "$CONTROL_PATH" ]; then
        # shellcheck disable=SC2086
        if ssh -S "$CONTROL_PATH" -O check $TARGET_IDENTITY_ARGS -p "$TARGET_PORT" "$TARGET_USER@$TARGET_HOST" >/dev/null 2>&1; then
            break
        fi
    fi
    if ! kill -0 "$AUTOSSH_PID" 2>/dev/null; then
        echo "ERROR: autossh exited before the master connection became ready" >&2
        wait "$AUTOSSH_PID" || true
        exit 1
    fi
    i=$((i + 1))
    sleep 1
done

if [ ! -S "$CONTROL_PATH" ]; then
    echo "ERROR: SSH master did not become ready" >&2
    exit 1
fi

echo "SSH master ready: ${TARGET_USER}@${TARGET_HOST}:${TARGET_PORT} via ${USM_USER}@${USM_HOST}:${USM_PORT}"
echo "SOCKS bridge listening on ${LISTEN_ADDR}:${LISTEN_PORT} -> ${TARGET_HOST} -> ${REMOTE_SOCKS_HOST}:${REMOTE_SOCKS_PORT}"

socat \
    "TCP-LISTEN:${LISTEN_PORT},bind=${LISTEN_ADDR},reuseaddr,fork" \
    EXEC:/usr/local/bin/bridge-connection.sh &
SOCAT_PID=$!

# If either long-running process exits, let Docker restart the container.
while :; do
    if ! kill -0 "$AUTOSSH_PID" 2>/dev/null; then
        echo "ERROR: autossh exited" >&2
        wait "$AUTOSSH_PID" || true
        exit 1
    fi
    if ! kill -0 "$SOCAT_PID" 2>/dev/null; then
        echo "ERROR: socat exited" >&2
        wait "$SOCAT_PID" || true
        exit 1
    fi
    sleep 5
done
