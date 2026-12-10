# The SimpleX bridge with the simplex-chat CLI it runs, one process per
# profile. Built locally by tooling/selfhost (docker compose build); never
# published as an image.
#
# simplex-chat is AGPL-3.0. This image runs the unmodified release binary,
# downloaded below; its source is https://github.com/simplex-chat/simplex-chat
# at the tag in SIMPLEX_CHAT_VERSION.

FROM golang:1.27-bookworm@sha256:d4287285014a0f2664e06158c254c19ac707abbdc2120e66cf6a5b6b6d29ed8f AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN MAUTRIX_VERSION=$(grep 'maunium.net/go/mautrix ' go.mod | awk '{print $2}') && \
    CGO_ENABLED=1 go build -tags goolm -trimpath \
      -ldflags="-s -w -X 'maunium.net/go/mautrix.GoModVersion=$MAUTRIX_VERSION'" \
      -o /out/mautrix-simplex ./cmd/mautrix-simplex

FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391 AS cli
ARG TARGETARCH
ARG SIMPLEX_CHAT_VERSION=v7.1.5
# amd64 as in the release's _sha256sums; arm64 is not listed there and was
# hashed from the same release.
ARG SIMPLEX_CHAT_SHA256_AMD64=c390d77490a8233ef7ddd83c755258df5b2f8b91e80da77847f70a74dc39e26d
ARG SIMPLEX_CHAT_SHA256_ARM64=508ea0c8f98eaa3b44fcc3250e085909d4ba46655f040404cac637f29d238365
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl && \
    case "$TARGETARCH" in \
      amd64) asset=simplex-chat-ubuntu-24_04-x86_64; sum=$SIMPLEX_CHAT_SHA256_AMD64 ;; \
      arm64) asset=simplex-chat-ubuntu-24_04-aarch64; sum=$SIMPLEX_CHAT_SHA256_ARM64 ;; \
      *) echo "no simplex-chat build for $TARGETARCH" >&2; exit 1 ;; \
    esac && \
    curl -fsSL -o /simplex-chat \
      "https://github.com/simplex-chat/simplex-chat/releases/download/$SIMPLEX_CHAT_VERSION/$asset" && \
    echo "$sum  /simplex-chat" | sha256sum -c - && \
    chmod 755 /simplex-chat

FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391
# gosu takes su-exec's arguments, which the self-hosting entrypoint uses to
# drop root.
RUN apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates gosu libgmp10 zlib1g libssl3t64 wget && \
    ln -s /usr/sbin/gosu /usr/local/bin/su-exec && \
    rm -rf /var/lib/apt/lists/*
COPY --from=cli /simplex-chat /usr/bin/simplex-chat
COPY --from=build /out/mautrix-simplex /usr/bin/mautrix-simplex
VOLUME /data
WORKDIR /data
CMD ["/usr/bin/mautrix-simplex", "-c", "/data/config.yaml", "--no-update"]
