# 独立高安全透明代理网关镜像：sing-box + iptables 硬 Kill-Switch
FROM ghcr.io/sagernet/sing-box:v1.14.11 AS sb

FROM alpine:3.21

RUN apk add --no-cache \
        iptables \
        ip6tables \
        iproute2 \
        jq \
        curl \
        python3 \
        ca-certificates \
        bind-tools

COPY --from=sb /usr/local/bin/sing-box /usr/local/bin/sing-box
COPY entrypoint.sh /usr/local/bin/net-entrypoint.sh
COPY ip-quality-audit.py /usr/local/bin/cage-ip-audit
RUN chmod 755 /usr/local/bin/net-entrypoint.sh /usr/local/bin/cage-ip-audit

ENTRYPOINT ["/usr/local/bin/net-entrypoint.sh"]
