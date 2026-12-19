#!/bin/bash
# ওয়ান-ক্লিক এডিটর — fresh Ubuntu VM-এ এক কমান্ডে ইনস্টল।
# ব্যবহার (VM-এ SSH করে):
#   curl -fsSL https://raw.githubusercontent.com/FAHIM23221/Single-Click-/main/deploy/install.sh | bash
# যা করে: Docker ইনস্টল (না থাকলে) -> repo clone/update -> শক্ত পাসওয়ার্ড
# বানানো (.env) -> docker compose up -d --build -> URL + পাসওয়ার্ড দেখানো।
set -euo pipefail

REPO_URL="https://github.com/FAHIM23221/Single-Click-.git"
APP_DIR="${APP_DIR:-$HOME/Single-Click-}"
PORT=8765

echo "=== ওয়ান-ক্লিক এডিটর ইনস্টল শুরু ==="

# --- 1. Docker ---
if ! command -v docker >/dev/null 2>&1; then
  echo "[1/5] Docker ইনস্টল হচ্ছে..."
  curl -fsSL https://get.docker.com | sudo sh
  sudo usermod -aG docker "$USER" || true
else
  echo "[1/5] Docker আগেই আছে: $(docker --version)"
fi
# sudo ছাড়া docker না চললে sudo দিয়ে চালাবো (নতুন গ্রুপ সেশন ছাড়া কাজ করে না)
DOCKER="docker"
if ! docker info >/dev/null 2>&1; then
  DOCKER="sudo docker"
fi
if ! $DOCKER compose version >/dev/null 2>&1; then
  echo "docker compose পাওয়া যাচ্ছে না — Docker ইনস্টল ঠিকমতো হয়নি।" >&2
  exit 1
fi

# --- 2. কোড ---
echo "[2/5] কোড নামানো হচ্ছে..."
if [ -d "$APP_DIR/.git" ]; then
  git -C "$APP_DIR" pull --ff-only
else
  command -v git >/dev/null 2>&1 || { sudo apt-get update -y && sudo apt-get install -y git; }
  git clone "$REPO_URL" "$APP_DIR"
fi
cd "$APP_DIR"

# --- 3. পাসওয়ার্ড (.env) ---
echo "[3/5] পাসওয়ার্ড ঠিক করা হচ্ছে..."
if [ ! -f .env ] || ! grep -q '^APP_PASSWORD=.\+' .env; then
  PW="$(head -c 18 /dev/urandom | base64 | tr -d '/+=' | head -c 20)"
  printf 'APP_PASSWORD=%s\n' "$PW" > .env
  chmod 600 .env
  echo "    নতুন পাসওয়ার্ড বানানো হয়েছে (নিচে দেখানো হবে, লিখে রাখুন)।"
else
  PW="$(grep '^APP_PASSWORD=' .env | cut -d= -f2-)"
  echo "    আগের পাসওয়ার্ডই থাকছে।"
fi

# --- 4. ফায়ারওয়াল (VM-এর ভেতরেরটা; Oracle কনসোলেরটা আলাদা) ---
echo "[4/5] ফায়ারওয়াল পোর্ট $PORT খোলা হচ্ছে (VM-এর ভেতরে)..."
if command -v ufw >/dev/null 2>&1 && sudo ufw status 2>/dev/null | grep -qi 'active'; then
  sudo ufw allow "$PORT/tcp" || true
fi
# Oracle Ubuntu ইমেজে iptables-এ REJECT রুল থাকে — সেটা থাকলে পোর্ট খুলি
if sudo iptables -L INPUT -n 2>/dev/null | grep -q 'REJECT'; then
  sudo iptables -I INPUT -p tcp --dport "$PORT" -j ACCEPT || true
  if command -v netfilter-persistent >/dev/null 2>&1; then
    sudo netfilter-persistent save >/dev/null 2>&1 || true
  fi
fi

# --- 5. চালু ---
echo "[5/5] অ্যাপ বিল্ড ও চালু হচ্ছে (প্রথমবার কয়েক মিনিট লাগতে পারে)..."
$DOCKER compose up -d --build

PUBLIC_IP="$(curl -fsS --max-time 5 https://api.ipify.org || hostname -I | awk '{print $1}')"
echo
echo "=================================================="
echo "✅ ওয়ান-ক্লিক এডিটর চালু হয়েছে!"
echo "   ঠিকানা : http://$PUBLIC_IP:$PORT"
echo "   পাসওয়ার্ড: $PW"
echo "=================================================="
echo "মনে রাখবেন:"
echo "1) ব্রাউজারে ঠিকানা খুললে পাসওয়ার্ড চাইবে — যেকোনো ইউজারনেম + এই পাসওয়ার্ড।"
echo "2) পেজ না খুললে Oracle কনসোলে Security List-এ পোর্ট $PORT খুলতে হবে"
echo "   (deploy/ORACLE-GUIDE-BN.md-তে ধাপে ধাপে আছে) — স্ক্রিপ্ট সেটা পারে না।"
echo "3) প্রথম এডিটে Whisper মডেল ডাউনলোড হবে, তাই প্রথমবার বেশি সময় লাগবে।"
echo "4) আপডেট করতে আবার এই একই কমান্ড চালালেই হবে।"
