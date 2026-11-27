# Build from the repository root with docker build -f backend-rust/Dockerfile .
FROM rust:1.100.0-bookworm AS build
WORKDIR /src
COPY backend-rust/Cargo.toml backend-rust/Cargo.lock backend-rust/build.rs ./
COPY backend-rust/src ./src
RUN cargo build --release --locked

FROM debian:bookworm-slim
WORKDIR /app
COPY --from=build /src/target/release/nightsky-backend /app/nightsky-backend
COPY backend/data/catalogs /app/assets/data/catalogs
COPY backend/legal /app/assets/legal
COPY backend/curated_bundle /app/assets/curated_bundle
COPY backend/panorama_packs/8k /app/assets/panorama_packs/8k
COPY backend/panorama_packs/SOURCES.md /app/assets/panorama_packs/SOURCES.md
COPY LICENSE /app/LICENSE
ENV NIGHTSKY_BIND=0.0.0.0:8080 NIGHTSKY_ASSETS=/app/assets NIGHTSKY_SOLVER_DB=/data/default_database.npz
EXPOSE 8080
USER 65532:65532
ENTRYPOINT ["/app/nightsky-backend"]
