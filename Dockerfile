FROM alpine:3.19
RUN apk add --no-cache bash curl jq grep
COPY chars.denylist.txt /chars.denylist.txt
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh
ENTRYPOINT ["/entrypoint.sh"]
