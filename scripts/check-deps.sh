#!/usr/bin/env bash
set -euo pipefail

# Self-enforce the 2-minute budget: the workflow's SIGTERM does not stop
# sudo/apt-get (it ignores it while dpkg runs and keeps the dpkg lock, so
# retries stall on the lock). timeout -k escalates to SIGKILL, which does.
if [[ -z "${CHECK_DEPS_WRAPPED:-}" ]] && command -v timeout >/dev/null 2>&1; then
  CHECK_DEPS_WRAPPED=1 exec timeout -k 10 115 bash "$0" "$@"
fi

# Never wait forever on a dpkg lock left by a killed attempt, and fail fast
# on a hung mirror instead of stalling the whole segment.
APT_OPTS=(-o DPkg::Lock::Timeout=30 -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20 -o Acquire::Retries=2)

echo "==> Installing streaming dependencies"
sudo apt-get "${APT_OPTS[@]}" update -y
sudo DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y --no-install-recommends \
  ffmpeg \
  xvfb \
  unclutter-xfixes \
  xdotool \
  x11-utils \
  pipewire \
  pipewire-pulse \
  wireplumber \
  pulseaudio-utils \
  fonts-liberation \
  ca-certificates \
  curl \
  python3 \
  yt-dlp
if ! command -v google-chrome >/dev/null 2>&1 && ! command -v chromium-browser >/dev/null 2>&1 && ! command -v chromium >/dev/null 2>&1; then
  echo "==> Installing Chromium"
  sudo DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y --no-install-recommends chromium-browser \
    || sudo DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y --no-install-recommends chromium
fi

if ! command -v gh >/dev/null 2>&1; then
  echo "==> Installing GitHub CLI"
  (type -p wget >/dev/null || sudo apt-get "${APT_OPTS[@]}" install -y wget) \
    && sudo mkdir -p -m 755 /etc/apt/keyrings \
    && out=$(mktemp) \
    && wget -nv -O"$out" https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    && cat "$out" | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null \
    && sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null \
    && sudo apt-get "${APT_OPTS[@]}" update -y \
    && sudo apt-get "${APT_OPTS[@]}" install -y gh
fi

ffmpeg -version | head -n 1
yt-dlp --version
echo "==> Dependencies ready"
