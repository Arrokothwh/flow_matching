#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

# ============================================================
# 0. Disable obsolete LunarG Vulkan repository
# ============================================================
# Some base images contain this expired version-specific repository:
# https://packages.lunarg.com/vulkan/1.3.275
#
# It now returns 404 and causes apt-get update to fail.

while IFS= read -r source_file; do
    echo "Disabling obsolete LunarG repository in: $source_file"

    case "$source_file" in
        *.list|/etc/apt/sources.list)
            sed -i \
                '\|packages\.lunarg\.com/vulkan/1\.3\.275|s|^[[:space:]]*deb|# Disabled obsolete LunarG repository: deb|' \
                "$source_file"
            ;;
        *.sources)
            # Deb822 source files are harder to edit line-by-line safely.
            # Rename the file so APT ignores it.
            mv "$source_file" "${source_file}.disabled"
            ;;
    esac
done < <(
    grep -RIl \
        --include='*.list' \
        --include='*.sources' \
        'packages\.lunarg\.com/vulkan/1\.3\.275' \
        /etc/apt/sources.list \
        /etc/apt/sources.list.d \
        2>/dev/null || true
)

# ============================================================
# 1. Install system tools — no Python installation
# ============================================================
apt-get update

apt-get install -y --no-install-recommends \
    build-essential \
    cmake \
    git \
    curl \
    wget \
    tmux \
    htop \
    gdb \
    nano \
    ffmpeg \
    libgl1 \
    libglib2.0-0 \
    ca-certificates \
    openssh-client

apt-get clean
rm -rf /var/lib/apt/lists/*

# ============================================================
# 2. Install Claude Code and OpenAI Codex CLI
# ============================================================
curl -fsSL https://claude.ai/install.sh | bash
curl -fsSL https://chatgpt.com/codex/install.sh | sh

# Ensure user-installed commands are on PATH.
SHELL_RC="$HOME/.bashrc"
if [[ "${SHELL:-}" == *"zsh"* ]]; then
    SHELL_RC="$HOME/.zshrc"
fi

touch "$SHELL_RC"

if ! grep -qF 'export PATH="$HOME/.local/bin:$PATH"' "$SHELL_RC"; then
    echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$SHELL_RC"
fi

export PATH="$HOME/.local/bin:$PATH"

# Add CODEX_HOME environment variable.
if ! grep -qF 'export CODEX_HOME=' "$SHELL_RC"; then
    echo 'export CODEX_HOME=/weka/oe-training-default/yuhengw/agent-home/codex' \
        >> "$SHELL_RC"
fi

export CODEX_HOME=/weka/oe-training-default/yuhengw/agent-home/codex

# Add CLAUDE_CONFIG_DIR environment variable.
if ! grep -qF 'export CLAUDE_CONFIG_DIR=' "$SHELL_RC"; then
    echo 'export CLAUDE_CONFIG_DIR=/weka/oe-training-default/yuhengw/agent-home/claude' \
        >> "$SHELL_RC"
fi

export CLAUDE_CONFIG_DIR=/weka/oe-training-default/yuhengw/agent-home/claude

# Set the claudec alias.
if ! grep -qF "alias claudec=" "$SHELL_RC"; then
    echo "alias claudec='CLAUDE_CODE_DISABLE_ADAPTIVE_THINKING=1 DISABLE_TELEMETRY=1 USER_TYPE=ant CLAUDE_CODE_UNDERCOVER=1 IS_SANDBOX=1 CLAUDE_CODE_EFFORT_LEVEL=max claude --dangerously-skip-permissions'" \
        >> "$SHELL_RC"
fi

# ============================================================
# 3. Install the GitHub SSH private key
# ============================================================
KEY_PATH="/weka/oe-training-default/yuhengw/beaker-interactive-image/.key"

if [[ ! -f "$KEY_PATH" ]]; then
    echo "Error: SSH key does not exist: $KEY_PATH" >&2
    exit 1
fi

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
install -m 600 "$KEY_PATH" "$HOME/.ssh/ai2"

# ============================================================
# 4. Configure GitHub SSH and Git identity
# ============================================================
SSH_CONFIG="$HOME/.ssh/config"

touch "$SSH_CONFIG"
chmod 600 "$SSH_CONFIG"

if ! grep -qE '^[[:space:]]*Host[[:space:]]+github\*[[:space:]]*$' \
    "$SSH_CONFIG"; then
    cat >> "$SSH_CONFIG" <<'EOF'
Host github*
  HostName github.com
  User git
  IdentityFile ~/.ssh/ai2
  IdentitiesOnly yes
EOF
fi

git config --global user.name "Arrokothwh"
git config --global user.email "arrokothwhi@gmail.com"

# ============================================================
# 5. Enable tmux mouse support
# ============================================================
TMUX_CONFIG="$HOME/.tmux.conf"

touch "$TMUX_CONFIG"

if ! grep -qE '^[[:space:]]*set(-option)?[[:space:]]+-g[[:space:]]+mouse[[:space:]]+on' \
    "$TMUX_CONFIG"; then
    cat >> "$TMUX_CONFIG" <<'EOF'
# Enable mouse scrolling, pane selection, and resizing
set -g mouse on
EOF
fi

if tmux list-sessions >/dev/null 2>&1; then
    tmux source-file "$TMUX_CONFIG"
fi

# ============================================================
# 6. Verification
# ============================================================
echo
echo "Installed versions:"
claude --version || true
codex --version || true
git --version
tmux -V
ffmpeg -version | head -n 1

echo
echo "Testing GitHub SSH authentication..."
ssh -o StrictHostKeyChecking=accept-new -T git@github.com || true

echo
echo "Setup complete."
echo "Restart your shell or run:"
echo "  source \"$SHELL_RC\""

# ============================================================
# 7. Remote access without SSH: VS Code tunnel
# ============================================================
# The job connects outwards to Microsoft's tunnel service, so no inbound SSH is
# needed. Open https://vscode.dev/tunnel/<tunnel name> in a browser (or use
# "Remote-Tunnels: Connect to Tunnel" in desktop VS Code) and work in its
# terminals.
#
# The first run on a host prints a GitHub device code to the job's log
# (`beaker job logs <job>`): enter it at https://github.com/login/device. The
# login is kept on weka, a folder per host, so that two jobs at once do not
# share one tunnel lock; a new host starts from a copy of the newest login.
#
# DEBUG_TUNNEL=0 skips this section. Nothing in it can fail the job.
start_tunnel() {
    local base=/weka/oe-training-default/yuhengw/agent-home/vscode-cli
    local host name data seed
    host="$(hostname -s)"
    name="${DEBUG_TUNNEL_NAME:-$host}"
    name="${name:0:20}"                       # a tunnel name has at most 20 characters
    data="$base/$host"
    mkdir -p "$data"

    if [[ ! -f "$data/token.json" ]]; then
        seed="$(ls -t "$base"/*/token.json 2>/dev/null | head -n 1 || true)"
        if [[ -n "$seed" ]]; then
            install -m 600 "$seed" "$data/token.json"
        fi
    fi

    if [[ ! -x "$HOME/.local/bin/code" ]]; then
        mkdir -p "$HOME/.local/bin"
        curl -fsSL 'https://code.visualstudio.com/sha/download?build=stable&os=cli-alpine-x64' \
            | tar -xz -C "$HOME/.local/bin" code
    fi

    # In the background, with its output in the job's log; started again if it exits.
    (
        export VSCODE_CLI_USE_FILE_KEYCHAIN=1  # keep the login in a file, not a desktop keyring
        while true; do
            "$HOME/.local/bin/code" tunnel \
                --accept-server-license-terms \
                --cli-data-dir "$data" \
                --name "$name" 2>&1 | sed -u 's/^/[tunnel] /' || true
            echo "[tunnel] exited; starting again in 30 s"
            sleep 30
        done
    ) &

    echo
    echo "VS Code tunnel: https://vscode.dev/tunnel/$name"
}

if [[ "${DEBUG_TUNNEL:-1}" != "0" ]]; then
    start_tunnel || echo "Warning: the VS Code tunnel could not be started." >&2
fi

exec /bin/sleep infinity
