FROM rust:1-slim-bookworm AS builder

WORKDIR /app/apps/ws-gateway

# Keep peak compile memory low on shared Coolify VPS hosts
ENV CARGO_BUILD_JOBS=2

# Cache crate dependencies before copying application source
COPY apps/ws-gateway/Cargo.toml apps/ws-gateway/Cargo.lock* ./
RUN mkdir -p src && echo "fn main() {}" > src/main.rs \
    && cargo build --release \
    && rm -rf src

# Build the actual Rust WebSocket gateway binary
COPY apps/ws-gateway/src ./src
RUN touch src/main.rs && cargo build --release --locked

FROM debian:bookworm-slim AS runner

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 1001 --home /nonexistent --shell /usr/sbin/nologin appuser

WORKDIR /app

COPY --from=builder --chown=appuser:appuser /app/apps/ws-gateway/target/release/laju-ws-gateway /usr/local/bin/laju-ws-gateway

ENV WS_HOST="0.0.0.0"
ENV WS_PORT="3005"
ENV RUST_LOG="laju_ws_gateway=info"

USER appuser

EXPOSE 3005

HEALTHCHECK --interval=5s --timeout=3s --start-period=10s --retries=10 \
  CMD curl -f http://127.0.0.1:3005/health || exit 1

CMD ["/usr/local/bin/laju-ws-gateway"]
