# Build stage
FROM --platform=$BUILDPLATFORM golang:1.27-alpine AS builder

# Build arguments for version information
ARG GIT_COMMIT=unknown
ARG BUILD_DATE=unknown

# Set automatically by BuildKit for each target platform
ARG TARGETOS
ARG TARGETARCH

# Install build dependencies
RUN apk add --no-cache git ca-certificates tzdata

WORKDIR /build

# Copy go mod files
COPY go.mod go.sum* ./

# Download dependencies
RUN go mod download

# Copy source code
COPY . .

# Build the application with version information
RUN CGO_ENABLED=0 GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH} go build \
    -ldflags="-w -s -X github.com/thomas/mavt/internal/version.GitCommit=${GIT_COMMIT} -X github.com/thomas/mavt/internal/version.BuildDate=${BUILD_DATE}" \
    -o mavt ./cmd/mavt

# Runtime stage
FROM alpine:latest

# Install ca-certificates for HTTPS requests
RUN apk --no-cache add ca-certificates tzdata

WORKDIR /app

# Copy binary and entrypoint script from builder
COPY --from=builder /build/mavt .
COPY docker-entrypoint.sh /usr/local/bin/

# Make entrypoint executable
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

# Create data directory
RUN mkdir -p /app/data

# Use non-root user
RUN addgroup -g 1000 mavt && \
    adduser -D -u 1000 -G mavt mavt && \
    chown -R mavt:mavt /app

USER mavt

# Set default environment variables
ENV MAVT_DATA_DIR=/app/data
ENV MAVT_CHECK_INTERVAL=1h
ENV MAVT_LOG_LEVEL=info

# Use entrypoint script to handle directory initialization
ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["./mavt", "-daemon"]
