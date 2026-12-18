#!/bin/bash

### prerequisites
# Domains are created
# user with sudo privileges, need to do "sudo su"
# Github repo is ready with all the changes.
# Version of augmento should be decided
# All docker images are pushed to docker repo
# Blank db is updated and latest dump of blank db should be used. 
# All variables are updated in the repo


# Finally Tag should be ready in augmento-lite repo. 


## Variables

AUGMENTO_VERSION="V-10"
GIT_REPO_URL="github.com/deeptek-IT/augmento-lite.git"
GIT_REPO_NAME="augmento-lite"
GIT_BRANCH="main"
INSTALLATION_DIRECTORY="/opt/deeptek"





## Git version verification and installation
if git --version &> /dev/null; then
    echo "Git is already installed: $(git --version)"
else
    echo "Git is not installed. Installing now..."
    sudo apt update && sudo apt install git -y

    if git --version &> /dev/null; then
        echo "Git installed successfully: $(git --version)"
    else
        echo "Git installation failed." >&2
        exit 1
    fi
fi





## Cloning the repo

mkdir -p $INSTALLATION_DIRECTORY
cd $INSTALLATION_DIRECTORY


read -p "GitHub username: " GIT_USER
read -s -p "GitHub token: " GIT_TOKEN
echo


if git clone --branch "$GIT_BRANCH" --single-branch "https://${GIT_USER}:${GIT_TOKEN}@${GIT_REPO_URL}"; then
    echo "Repository cloned successfully."
else
    echo "Git clone failed." >&2
    unset GIT_TOKEN
    exit 1
fi

# Remove the token from the saved remote URL
cd "$(basename "$GIT_REPO_URL" .git)" || exit 1
git remote set-url origin "https://${GIT_REPO_URL}"

unset GIT_TOKEN


cd $GIT_REPO_NAME
git checkout refs/tags/$AUGMENTO_VERSION



## Docker version verification and installation

docker_ok=false
compose_ok=false

if docker --version &> /dev/null; then
    docker_ok=true
    echo "Docker is installed: $(docker --version)"
else
    echo "Docker is NOT installed."
fi

if docker compose version &> /dev/null; then
    compose_ok=true
    echo "Docker Compose is installed: $(docker compose version)"
else
    echo "Docker Compose is NOT installed."
fi

if $docker_ok && $compose_ok; then
    echo "Nothing to do."
    exit 0
fi

echo "Installing Docker / Docker Compose..."

cd $INSTALLATION_DIRECTORY/$GIT_REPO_NAME || { echo "Directory $INSTALLATION_DIRECTORY/$GIT_REPO_NAME not found." >&2; exit 1; }
sudo sh install_scripts/docker_docker_compose.sh

# Verify after install
if docker --version &> /dev/null && docker compose version &> /dev/null; then
    echo "Installation successful:"
    docker --version
    docker compose version
else
    echo "Installation failed or incomplete." >&2
    exit 1
fi




## Docker login

read -s -p "Docker Hub username: " DOCKER_USER
read -s -p "Docker Hub password/token for $DOCKER_USER: " DOCKER_PASSWORD

echo

if echo "$DOCKER_PASSWORD" | docker login -u "$DOCKER_USER" --password-stdin; then
    echo "Docker Hub login successful."
else
    echo "Docker Hub login failed." >&2
    exit 1
fi

unset DOCKER_PASSWORD




## Starting services

cd $INSTALLATION_DIRECTORY/$GIT_REPO_NAME
docker compose up -d



## waiting for all services to get stable 
sleep 300


## Adding workflows 
cd /opt/deeptek/$GIT_REPO_NAME/orch_workflows
sh adding_workflows.sh



## Adding credentials to creds service 

cd /opt/deeptek/$GIT_REPO_NAME
sh add_credentials_in_creds.sh





## minio bucket setup

sh minio-bucket-setup.sh



## creating the backup folder 

cd $INSTALLATION_DIRECTORY
mkdir -p augmento-backups




## Verify if zip, unzip and rsync installed, if not install it

if zip -v &> /dev/null; then
    echo "zip is already installed: $(zip -v | sed -n '2p')"
else
    echo "zip is not installed. Installing..."
    sudo apt install zip -y
    if zip -v &> /dev/null; then
        echo "zip installed successfully."
    else
        echo "zip installation failed." >&2
        exit 1
    fi
fi

# ---- unzip ----
if unzip -v &> /dev/null; then
    echo "unzip is already installed: $(unzip -v | head -n 1)"
else
    echo "unzip is not installed. Installing..."
    sudo apt install unzip -y
    if unzip -v &> /dev/null; then
        echo "unzip installed successfully."
    else
        echo "unzip installation failed." >&2
        exit 1
    fi
fi

# ---- rsync ----
if rsync --version &> /dev/null; then
    echo "rsync is already installed: $(rsync --version | head -n 1)"
else
    echo "rsync is not installed. Installing..."
    sudo apt install rsync -y
    if rsync --version &> /dev/null; then
        echo "rsync installed successfully."
    else
        echo "rsync installation failed." >&2
        exit 1
    fi
fi

