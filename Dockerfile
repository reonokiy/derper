# renovate: datasource=github-releases depName=tailscale/tailscale
ARG TAILSCALE_VERSION=v1.106.4

FROM golang:1.27-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280 AS build

ARG TAILSCALE_VERSION
ENV CGO_ENABLED=0 GOBIN=/out GOTOOLCHAIN=local
RUN go install "tailscale.com/cmd/derper@${TAILSCALE_VERSION}" && \
    go version -m /out/derper | awk -v ver="${TAILSCALE_VERSION}" '$1 == "mod" && $2 == "tailscale.com" && $3 == ver { found = 1 } END { exit !found }'

FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
ARG TAILSCALE_VERSION
LABEL org.opencontainers.image.source="https://github.com/reonokiy/derper" \
      org.opencontainers.image.description="Pinned Tailscale DERP relay for Headscale" \
      org.opencontainers.image.version="${TAILSCALE_VERSION}"
COPY --from=build --chown=65532:65532 /out/derper /usr/local/bin/derper
USER 65532:65532
EXPOSE 8080/tcp 3478/udp
ENTRYPOINT ["/usr/local/bin/derper"]
