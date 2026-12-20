#!/bin/bash
# Idempotent augmento-lite installer: safe to run multiple times.
#
### prerequisites
# Domains are created
# User with sudo privileges (or run as root)
# Github repo is ready with all the changes
# Version of augmento should be decided
# All docker images are pushed to docker repo
# Blank db is updated and latest dump of blank db should be used
# All variables are updated in the repo
# Finally the tag should be ready in the augmento-lite repo
#
# Optional environment variables (to run non-interactively):
#   GIT_USER, GIT_TOKEN, DOCKER_USER, DOCKER_PASSWORD
#   AUGMENTO_VERSION   override the version/tag below
#   FORCE_RERUN=1      ignore "already done" markers and re-run the one-time steps

set -euo pipefail

## Variables
AUGMENTO_VERSION="${AUGMENTO_VERSION:-V-11}"
GIT_REPO_URL="github.com/deeptek-IT/augmento-lite.git"
GIT_REPO_NAME="augmento-lite"
GIT_BRANCH="main"
INSTALLATION_DIRECTORY="/opt/deeptek"

REPO_DIR="$INSTALLATION_DIRECTORY/$GIT_REPO_NAME"
STATE_DIR="$INSTALLATION_DIRECTORY/.install_state"

# Use sudo only when not already root
if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi

mkdir -p "$INSTALLATION_DIRECTORY" "$STATE_DIR"

if [ "${FORCE_RERUN:-0}" = "1" ]; then
    echo "FORCE_RERUN=1: clearing step markers."
    rm -f "$STATE_DIR"/*.done
fi

## Helpers

# Run a command only once; the marker is written only if it succeeds.
run_once() {
    local name="$1"; shift
    if [ -f "$STATE_DIR/$name.done" ]; then
        echo "[skip] '$name' already completed. (FORCE_RERUN=1 to repeat)"
        return 0
    fi
    echo "[run ] $name"
    "$@"
    touch "$STATE_DIR/$name.done"
}

# Install a package only if its command is missing.
ensure_pkg() {
    local cmd="$1" pkg="${2:-$1}"
    if command -v "$cmd" &> /dev/null; then
        echo "$cmd is already installed."
    else
        echo "$cmd is not installed. Installing..."
        $SUDO apt-get update -y
        $SUDO apt-get install -y "$pkg"
        command -v "$cmd" &> /dev/null || { echo "$cmd installation failed." >&2; exit 1; }
        echo "$cmd installed successfully."
    fi
}

GIT_CREDS_LOADED=false
load_git_creds() {
    $GIT_CREDS_LOADED && return 0
    if [ -z "${GIT_USER:-}" ]; then read -r -p "GitHub username: " GIT_USER; fi
    if [ -z "${GIT_TOKEN:-}" ]; then read -r -s -p "GitHub token: " GIT_TOKEN; echo; fi
    GIT_CREDS_LOADED=true
}

## Git installation
ensure_pkg git

## Clone (or update) the repo
if [ -d "$REPO_DIR/.git" ]; then
    echo "Repository already present at $REPO_DIR."
else
    if [ -e "$REPO_DIR" ]; then
        echo "$REPO_DIR exists but is not a git repository. Move it away and re-run." >&2
        exit 1
    fi
    load_git_creds
    cd "$INSTALLATION_DIRECTORY"
    if git clone --branch "$GIT_BRANCH" --single-branch \
        "https://${GIT_USER}:${GIT_TOKEN}@${GIT_REPO_URL}" "$GIT_REPO_NAME"; then
        echo "Repository cloned successfully."
    else
        echo "Git clone failed." >&2
        exit 1
    fi
    # Remove the token from the saved remote URL
    git -C "$REPO_DIR" remote set-url origin "https://${GIT_REPO_URL}"
fi

cd "$REPO_DIR"

## Check out the requested tag (fetch only if the tag is not known locally)
if ! git rev-parse -q --verify "refs/tags/$AUGMENTO_VERSION" > /dev/null; then
    echo "Tag $AUGMENTO_VERSION not found locally; fetching..."
    load_git_creds
    git fetch "https://${GIT_USER}:${GIT_TOKEN}@${GIT_REPO_URL}" \
        "+refs/tags/*:refs/tags/*"
    git rev-parse -q --verify "refs/tags/$AUGMENTO_VERSION" > /dev/null \
        || { echo "Tag $AUGMENTO_VERSION does not exist in the repo." >&2; exit 1; }
fi

if [ "$(git rev-parse HEAD)" = "$(git rev-parse "refs/tags/$AUGMENTO_VERSION^{commit}")" ]; then
    echo "Already on $AUGMENTO_VERSION."
else
    # Fail loudly rather than silently discarding local changes
    git checkout "refs/tags/$AUGMENTO_VERSION"
fi
unset GIT_TOKEN || true

## Docker installation (only if something is missing)
if docker --version &> /dev/null && docker compose version &> /dev/null; then
    echo "Docker and Docker Compose already installed:"
    docker --version
    docker compose version
else
    echo "Installing Docker / Docker Compose..."
    $SUDO sh "$REPO_DIR/install_scripts/docker_docker_compose.sh"
    if docker --version &> /dev/null && docker compose version &> /dev/null; then
        echo "Installation successful."
    else
        echo "Docker installation failed or incomplete." >&2
        exit 1
    fi
fi

## Docker login (skipped if already logged in)
docker_logged_in() {
    local cfg="${DOCKER_CONFIG:-$HOME/.docker}/config.json"
    [ -f "$cfg" ] && grep -q '"auths"' "$cfg" && grep -q 'index.docker.io' "$cfg"
}

if docker_logged_in; then
    echo "Already logged in to Docker Hub."
else
    if [ -z "${DOCKER_USER:-}" ]; then read -r -p "Docker Hub username: " DOCKER_USER; fi
    if [ -z "${DOCKER_PASSWORD:-}" ]; then
        read -r -s -p "Docker Hub password/token for $DOCKER_USER: " DOCKER_PASSWORD; echo
    fi
    if echo "$DOCKER_PASSWORD" | docker login -u "$DOCKER_USER" --password-stdin; then
        echo "Docker Hub login successful."
    else
        echo "Docker Hub login failed." >&2
        exit 1
    fi
    unset DOCKER_PASSWORD
fi

## Starting services (docker compose up -d is already idempotent)
cd "$REPO_DIR"
docker compose up -d

## Wait for services to stabilise
wait_for_services() {
    local timeout=300 interval=10 elapsed=0
    while [ "$elapsed" -lt "$timeout" ]; do
        if ! docker compose ps --format '{{.Status}}' | grep -Eqi 'starting|restarting|unhealthy'; then
            return 0
        fi
        sleep "$interval"
        elapsed=$((elapsed + interval))
    done
    echo "Warning: some services still not healthy after ${timeout}s." >&2
}

if [ -f "$STATE_DIR/services_stabilized.done" ]; then
    # Re-run: just make sure nothing is mid-restart
    wait_for_services
else
    # First run: full settle time, as in the original script
    echo "First run: waiting 300s for services to settle..."
    sleep 300
    touch "$STATE_DIR/services_stabilized.done"
fi

## One-time setup steps (each is skipped on re-runs once it has succeeded)
run_once add_workflows         bash -c "cd '$REPO_DIR/orch_workflows' && sh adding_workflows.sh"
run_once add_credentials       bash -c "cd '$REPO_DIR' && sh add_credentials_in_creds.sh"
run_once minio_bucket_setup    bash -c "cd '$REPO_DIR' && sh minio-bucket-setup.sh"

## Backup folder
mkdir -p "$INSTALLATION_DIRECTORY/augmento-backups"

## Utilities
ensure_pkg zip
ensure_pkg unzip
ensure_pkg rsync

echo "Augmento $AUGMENTO_VERSION installation/update complete."
