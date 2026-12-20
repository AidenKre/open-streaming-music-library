# Built by docker-compose.yml from the backend/ folder (the build context).

FROM python:3.12-slim-trixie AS builder
COPY --from=ghcr.io/astral-sh/uv:0.9.10 /uv /usr/local/bin/uv
ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    UV_PYTHON=/usr/local/bin/python3.12 \
    UV_PROJECT_ENVIRONMENT=/app/.venv
WORKDIR /app
COPY pyproject.toml uv.lock ./
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --frozen --no-dev --no-install-project \
    && find /app/.venv -type d -name tests -prune -exec rm -rf {} +
COPY app ./app
RUN python -m compileall -q app

FROM python:3.12-slim-trixie
# The purge drops GPU drivers ffmpeg's packages pull in (about 180 MB): no binary
# links them, they are only loaded to render video, and the server handles audio only.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ffmpeg libchromaprint-tools libarchive13t64 \
    && rm -rf /var/lib/apt/lists/* \
    && dpkg --purge --force-depends libgl1-mesa-dri mesa-libgallium libllvm19 libz3-4
WORKDIR /app
COPY --from=builder /app/.venv /app/.venv
COPY --from=builder /app/app /app/app
COPY --chmod=0755 docker/start.sh /usr/local/bin/osml-start
COPY --chmod=0755 docker/osml-admin /usr/local/bin/osml-admin
ENV PATH=/app/.venv/bin:$PATH \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    HOME=/tmp
EXPOSE 8000
ENTRYPOINT ["osml-start"]
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1", "--timeout-graceful-shutdown", "30"]
