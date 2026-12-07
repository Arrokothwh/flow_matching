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
# 7. (Optional) Start Claude Remote Control in a detached tmux session
# ============================================================
# Set RC_DIR (a git repo on weka) in the Beaker spec to enable this.
# Prerequisite: a full claude.ai login in CLAUDE_CONFIG_DIR on weka
# (`claude auth login`; `claude setup-token` / CLAUDE_CODE_OAUTH_TOKEN /
# ANTHROPIC_API_KEY do NOT work for Remote Control).
# The trust / enable prompts on first run are answered automatically below.
# Attach with: tmux attach -t rc
RC_DIR="${RC_DIR:-}"
RC_SPAWN="${RC_SPAWN:-worktree}"            # same-dir | worktree | session
RC_PERMISSION_MODE="${RC_PERMISSION_MODE:-bypassPermissions}"

if [[ -n "$RC_DIR" ]]; then
    if [[ ! -d "$RC_DIR" ]]; then
        echo "Warning: RC_DIR does not exist: $RC_DIR (Remote Control not started)" >&2
    else
        echo "Starting Claude Remote Control in tmux session 'rc' (dir: $RC_DIR, spawn: $RC_SPAWN)"
        tmux new-session -d -s rc -c "$RC_DIR" \
            "env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN -u CLAUDE_CODE_OAUTH_TOKEN \
                IS_SANDBOX=1 DISABLE_TELEMETRY=1 \
                claude remote-control --spawn '$RC_SPAWN' --permission-mode '$RC_PERMISSION_MODE'; \
             echo '[remote-control exited]'; exec bash"

        # Nobody can type into the job, so answer the first-run prompts
        # ("Trust <dir>? [y/N]" and "Enable Remote Control? (y/n)") automatically.
        (
            for _ in $(seq 1 90); do
                sleep 2
                # only the last non-empty line, so a prompt already answered is not answered again
                pane="$(tmux capture-pane -p -J -t rc 2>/dev/null | grep -v '^[[:space:]]*$' | tail -n 1 || true)"
                if grep -qE 'Trust .*\[y/N\]|Enable Remote Control\? *\(y/n\)' <<<"$pane"; then
                    tmux send-keys -t rc y Enter
                    sleep 3
                fi
            done
        ) &

        # The Remote Control URL only shows up inside the tmux pane: mirror it into
        # the job log (Beaker logs) so it can be opened without attaching.
        (
            seen=""
            n=0
            while tmux has-session -t rc 2>/dev/null; do
                sleep 5
                n=$((n + 1))
                pane="$(tmux capture-pane -p -J -t rc 2>/dev/null || true)"
                for url in $(grep -oE 'https://claude\.ai/[^[:space:]"'"'"')>]+' <<<"$pane" | sort -u); do
                    if [[ " $seen " != *" $url "* ]]; then
                        echo "[remote-control] URL: $url"
                        seen="$seen $url"
                    fi
                done
                # Full screen once early on, then every 10 minutes, for diagnostics.
                if (( n == 6 || n % 120 == 0 )) || grep -q '\[remote-control exited\]' <<<"$pane"; then
                    echo "[remote-control] ---- tmux pane 'rc' ----"
                    grep -v '^[[:space:]]*$' <<<"$pane" | sed 's/^/[remote-control] | /' || true
                    echo "[remote-control] -----------------------"
                    grep -q '\[remote-control exited\]' <<<"$pane" && break
                fi
            done
        ) &
    fi
fi

exec /bin/sleep infinity
