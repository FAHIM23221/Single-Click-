# ওয়ান-ক্লিক এডিটর — container image (সার্ভারে চালানোর জন্য)
# Build context = repo root (one-click-editor/ ফোল্ডার):
#   docker build -f web/Dockerfile -t one-click-editor .
# Normally you don't run this by hand — use docker-compose.yml / deploy/install.sh.
#
# Whisper model is NOT baked into the image (medium ~1.5GB). It downloads on
# first job into OCE_WHISPER_CACHE (/app/models, a persistent volume), so the
# first edit takes a few extra minutes; after that it's cached.
FROM python:3.12-slim

# ffmpeg (libass for karaoke captions), fontconfig, Bengali fallback font
RUN apt-get update && apt-get install -y --no-install-recommends \
      ffmpeg fontconfig fonts-noto-core curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Hind Siliguri (বাংলা ক্যাপশন ফন্ট) — system-wide so non-root user sees it
RUN mkdir -p /usr/share/fonts/truetype/hindsiliguri \
 && cd /usr/share/fonts/truetype/hindsiliguri \
 && curl -fsSLO https://github.com/google/fonts/raw/main/ofl/hindsiliguri/HindSiliguri-Bold.ttf \
 && curl -fsSLO https://github.com/google/fonts/raw/main/ofl/hindsiliguri/HindSiliguri-Regular.ttf \
 && curl -fsSLO https://github.com/google/fonts/raw/main/ofl/hindsiliguri/HindSiliguri-Medium.ttf \
 && fc-cache -f

# Pinned to the versions verified locally (2026-12-19)
RUN pip install --no-cache-dir \
      faster-whisper==1.2.1 \
      auto-editor==31.12.0

# Non-root runtime user
RUN useradd --create-home --uid 10001 editor \
 && mkdir -p /app/web/data /app/models \
 && chown -R editor:editor /app

WORKDIR /app
COPY --chown=editor:editor edit.py edit.sh ./
COPY --chown=editor:editor web/server.py web/index.html ./web/
RUN chmod +x edit.sh

ENV PORT=8765 \
    OCE_FONT_DIR=/usr/share/fonts/truetype/hindsiliguri \
    OCE_WHISPER_CACHE=/app/models \
    HF_HOME=/app/models/hf \
    PYTHONUNBUFFERED=1
# APP_PASSWORD is passed at runtime (compose .env) — never bake it in.

USER editor
EXPOSE 8765
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD python3 -c "import os,urllib.request,base64; r=urllib.request.Request('http://127.0.0.1:%s/'%os.environ.get('PORT','8765')); p=os.environ.get('APP_PASSWORD',''); r.add_header('Authorization','Basic '+base64.b64encode(('x:'+p).encode()).decode()) if p else None; urllib.request.urlopen(r,timeout=4)" || exit 1
CMD ["python3", "web/server.py"]
