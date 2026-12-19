# ওয়ান-ক্লিক এডিটর — container image (সার্ভারে চালানোর জন্য)
# Build context = one-click-editor/ ফোল্ডার:
#   docker build -f web/Dockerfile -t one-click-editor .
#   docker run -p 8765:8765 -e APP_PASSWORD=... -v oce-data:/app/web/data one-click-editor
FROM python:3.12-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
      ffmpeg fonts-noto-core curl \
    && rm -rf /var/lib/apt/lists/*

# Hind Siliguri (বাংলা ক্যাপশন ফন্ট)
RUN mkdir -p /root/.local/share/fonts && cd /root/.local/share/fonts \
 && curl -fsSLO https://github.com/google/fonts/raw/main/ofl/hindsiliguri/HindSiliguri-Bold.ttf \
 && curl -fsSLO https://github.com/google/fonts/raw/main/ofl/hindsiliguri/HindSiliguri-Regular.ttf \
 && fc-cache -f >/dev/null 2>&1 || true

RUN pip install --no-cache-dir faster-whisper auto-editor

WORKDIR /app
COPY edit.py edit.sh ./
COPY web/server.py web/index.html ./web/
RUN mkdir -p web/data \
 && mkdir -p /root/workspace/projects/remotion-test/.venv-whisper/bin \
             /root/workspace/projects/remotion-test/.venv-tools/bin \
 && ln -s "$(command -v python3)" /root/workspace/projects/remotion-test/.venv-whisper/bin/python \
 && ln -s "$(command -v auto-editor)" /root/workspace/projects/remotion-test/.venv-tools/bin/auto-editor

ENV PORT=8765
EXPOSE 8765
CMD ["python3", "web/server.py"]
