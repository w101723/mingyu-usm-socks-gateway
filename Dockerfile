FROM alpine:3.22

RUN apk add --no-cache \
    openssh-client \
    autossh \
    socat \
    netcat-openbsd \
    ca-certificates

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY bridge-connection.sh /usr/local/bin/bridge-connection.sh

RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/bridge-connection.sh \
    && mkdir -p /run/usm-socks /data

EXPOSE 8000/tcp

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
