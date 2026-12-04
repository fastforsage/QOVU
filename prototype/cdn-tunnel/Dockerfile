FROM alpine:3.19

RUN apk add --no-cache iproute2 iptables ca-certificates tzdata
COPY bin/server /usr/local/bin/server
ENTRYPOINT ["/usr/local/bin/server"]
