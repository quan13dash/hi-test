#!/usr/bin/env bash
set -euo pipefail

# Self-enforce the 2-minute budget with a process-group kill. Plain
# `timeout` only signals the script leader: sudo/apt-get ignore SIGTERM
# while dpkg runs and survive as orphans holding the dpkg lock, so the
# install ran 7+ minutes despite the limit. Run the real script in its own
# session and SIGKILL the whole group at the deadline.
if [[ -z "${CHECK_DEPS_WRAPPED:-}" ]] && command -v python3 >/dev/null 2>&1; then
  CHECK_DEPS_WRAPPED=1 exec python3 - "$0" "$@" <<'PYEOF'
import os, signal, subprocess, sys
proc = subprocess.Popen(["bash", sys.argv[1], *sys.argv[2:]], start_new_session=True)
try:
    sys.exit(proc.wait(timeout=115))
except subprocess.TimeoutExpired:
    print("Dependency install exceeded 115s; killing process group", flush=True)
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    proc.wait()
    # Kill the whole action and rerun it immediately on a fresh runner:
    # dispatch the same workflow again, then cancel this run. The reason
    # input carries a retry counter so a permanently slow install cannot
    # loop forever (max 3 reruns).
    import re
    repo = os.environ.get("GITHUB_REPOSITORY", "")
    run_id = os.environ.get("GITHUB_RUN_ID", "")
    ref = os.environ.get("GITHUB_WORKFLOW_REF", "")
    workflow = ref.split("@")[0].rsplit("/", 1)[-1] if ref else ""
    # Retry counter in a repo variable (workflow inputs are not exposed as
    # env here), reset by any successful install below via the same variable.
    retries = 0
    if repo:
        got = subprocess.run(
            ["gh", "variable", "get", "INSTALL_TIMEOUT_RERUNS", "--repo", repo],
            capture_output=True, text=True, check=False,
        )
        m = re.search(r"(\d+)", got.stdout or "")
        retries = int(m.group(1)) if m else 0
    if repo and run_id and workflow and retries < 3:
        segment = os.environ.get("SEGMENT_NUMBER", "1")
        print(f"Dispatching fresh {workflow} run (rerun {retries + 1}/3) and cancelling this run", flush=True)
        subprocess.run(
            ["gh", "workflow", "run", workflow, "--repo", repo,
             "-f", f"segment={segment}",
             "-f", f"reason=install-timeout-rerun-{retries + 1}"],
            check=False,
        )
        subprocess.run(
            ["gh", "variable", "set", "INSTALL_TIMEOUT_RERUNS",
             "--body", str(retries + 1), "--repo", repo],
            check=False,
        )
        subprocess.run(["gh", "run", "cancel", run_id, "--repo", repo], check=False)
    sys.exit(124)
PYEOF
fi

# Never wait forever on a dpkg lock left by a killed attempt, and fail fast
# on a hung mirror instead of stalling the whole segment.
APT_OPTS=(-o DPkg::Lock::Timeout=30 -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20 -o Acquire::Retries=2)

echo "==> Installing streaming dependencies"
# Only install what is missing: on the runner most of these are preinstalled,
# and a full apt update+install is what blew past the 2-minute budget.
PACKAGES=(ffmpeg xvfb unclutter-xfixes xdotool x11-utils pipewire pipewire-pulse
  wireplumber pulseaudio-utils fonts-liberation ca-certificates curl python3 yt-dlp)
MISSING=()
for pkg in "${PACKAGES[@]}"; do
  dpkg -s "$pkg" >/dev/null 2>&1 || MISSING+=("$pkg")
done
if (( ${#MISSING[@]} > 0 )); then
  echo "==> Missing: ${MISSING[*]}"
  sudo apt-get "${APT_OPTS[@]}" update -y
  sudo DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y --no-install-recommends "${MISSING[@]}"
else
  echo "==> All streaming dependencies already present"
fi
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
if [[ -n "${GITHUB_REPOSITORY:-}" ]] && command -v gh >/dev/null 2>&1; then
  gh variable set INSTALL_TIMEOUT_RERUNS --body "0" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1 || true
fi
echo "==> Dependencies ready"
