#!/usr/bin/env bash
# deploy.sh: deploys the voting app on the three servers. Run it from the root of the repository after terraform apply.
#
# What a good deploy script does:
#   - strict mode (set -euo pipefail)
#   - the addresses come from `terraform output`, never typed by hand
#   - the order is: the data machine first, then the worker, then the web machine
#   - a health check after each tier, and a non-zero exit if anything fails
#   - idempotent: running it twice breaks nothing
#
# The application's code is in this repository (vote/, worker/, result/), and every server must run the same code.
set -euo pipefail
cd "$(dirname "$0")"


# Load database password from outside the repository
DB_PASSWORD_FILE="${DB_PASSWORD_FILE:-$HOME/.config/votingapp/db_password}"

# Verify the password file exists and is not empty
if [ ! -s "$DB_PASSWORD_FILE" ]; then
    echo "ERROR: Database password file is missing or empty." >&2
    exit 1
fi

DB_PASSWORD=$(cat "$DB_PASSWORD_FILE")


# Verify the password is not empty
test -n "$DB_PASSWORD"

# Retrieve server IP addresses from terraform outputs
WEB_PUBLIC_IP=$(terraform -chdir=terraform output -raw web_public_ip)
WEB_PRIVATE_IP=$(terraform -chdir=terraform output -raw web_private_ip)
WORKER_PRIVATE_IP=$(terraform -chdir=terraform output -raw worker_private_ip)
DATA_PRIVATE_IP=$(terraform -chdir=terraform output -raw data_private_ip)

echo "Web public IP: $WEB_PUBLIC_IP"
echo "Web private IP: $WEB_PRIVATE_IP"
echo "Worker private IP: $WORKER_PRIVATE_IP"
echo "Data private IP: $DATA_PRIVATE_IP"

#===================================================================
               # Generate and wait for SSH configuration
#===================================================================


REPO_DIR=$(pwd -P)

cat > ssh_config <<EOF
Host votingapp-*
    User ubuntu
    IdentityFile "$REPO_DIR/votingapp.pem"
    IdentitiesOnly yes
    UserKnownHostsFile "$REPO_DIR/known_hosts"
    StrictHostKeyChecking accept-new
    ServerAliveInterval 15
    ServerAliveCountMax 3
    ConnectTimeout 10

Host votingapp-web
    HostName $WEB_PUBLIC_IP

Host votingapp-worker
    HostName $WORKER_PRIVATE_IP
    ProxyJump votingapp-web

Host votingapp-data
    HostName $DATA_PRIVATE_IP
    ProxyJump votingapp-web
EOF

chmod 600 ssh_config

echo "SSH configuration generated successfully."


# Wait for SSH connectivity

echo "Waiting for servers to become accessible..."

for host in votingapp-web votingapp-data votingapp-worker; do

    READY=false

    for attempt in $(seq 1 30); do

        if timeout 20 ssh -F ssh_config \
            -o BatchMode=yes \
            -o ConnectTimeout=5 \
            "$host" true; then

            echo "$host is accessible."
            READY=true
            break

        fi

        echo "Waiting for $host: attempt $attempt/30"
        sleep 5

    done

    if [ "$READY" != "true" ]; then
        echo "ERROR: Unable to connect to $host." >&2
        exit 1
    fi

done

echo "All servers are accessible through SSH."


#==========================================================================
                    # Install and configure Redis
#==========================================================================


echo "Installing Redis on the data server..."

ssh -F ssh_config votingapp-data bash -s -- "$DATA_PRIVATE_IP" <<'REMOTE'

set -euo pipefail

DATA_IP="$1"

echo "Data server private IP: $DATA_IP"

sudo apt-get update
sudo apt-get install -y redis-server redis-tools

# Configure Redis listening address
sudo sed -i -E 's/^bind[[:space:]]+.*/bind 0.0.0.0 ::1/' /etc/redis/redis.conf

# Disable protected mode for the isolated lab
sudo sed -i -E 's/^protected-mode[[:space:]]+.*/protected-mode no/' /etc/redis/redis.conf

# Verify Redis configuration
sudo grep -Fx "bind 0.0.0.0 ::1" /etc/redis/redis.conf
sudo grep -Fx "protected-mode no" /etc/redis/redis.conf




# Enable and restart Redis
sudo systemctl enable redis-server
sudo systemctl restart redis-server

# Verify Redis service is running
sudo systemctl is-active --quiet redis-server

# Verify Redis responds on its private IP
test "$(redis-cli -h "$DATA_IP" ping)" = "PONG"

echo "Redis configuration successful."

REMOTE

#====================================================================
                        # Install and configure PostgreSQL
#====================================================================

echo "Installing PostgreSQL on the data server..."

ssh -F ssh_config votingapp-data bash -s -- "$DATA_PRIVATE_IP" <<'REMOTE'

set -euo pipefail

DATA_IP="$1"

# Install PostgreSQL
sudo apt-get -o DPkg::Lock::Timeout=120 install -y postgresql postgresql-contrib

# Enable and start PostgreSQL
sudo systemctl enable --now postgresql

# Find the configuration file
PG_CONFIG=$(sudo -u postgres psql -X -Atqc "SHOW config_file;")

echo "PostgreSQL configuration file: $PG_CONFIG"

# Configure PostgreSQL listening addresses
sudo sed -i -E "s/^[#[:space:]]*listen_addresses[[:space:]]*=.*/listen_addresses = '*'/" "$PG_CONFIG"

# Verify listening configuration
sudo grep -Fx "listen_addresses = '*'" "$PG_CONFIG"

# Locate PostgreSQL authentication file
PG_HBA=$(sudo -u postgres psql -X -Atqc "SHOW hba_file;")

echo "PostgreSQL authentication file: $PG_HBA"

# Allow authenticated connections from the VPC
VPC_CIDR="10.0.0.0/16"

RULE="host all all $VPC_CIDR scram-sha-256"

# Add the rule only if it does not already exist
if ! sudo grep -Fxq "$RULE" "$PG_HBA"; then

    printf '\n%s\n' "$RULE" | sudo tee -a "$PG_HBA" > /dev/null

fi

# Verify authentication rule
sudo grep -Fx "$RULE" "$PG_HBA"

echo "PostgreSQL configuration files updated."

REMOTE

# Configure PostgreSQL user password
echo "Configuring PostgreSQL authentication..."

printf '%s\n%s\n' "$DB_PASSWORD" "$DB_PASSWORD" |
    ssh -T -F ssh_config votingapp-data \
    "sudo -n -u postgres psql -X -v ON_ERROR_STOP=1 -c '\password postgres'"

echo "PostgreSQL password configured."

# Apply and verify PostgreSQL configuration
echo "Verifying PostgreSQL configuration..."

ssh -F ssh_config votingapp-data bash -s -- "$DATA_PRIVATE_IP" <<'REMOTE'

set -euo pipefail

DATA_IP="$1"

# Check authentication configuration for errors
test "$(sudo -u postgres psql -X -Atqc \
    'SELECT count(*) FROM pg_hba_file_rules WHERE error IS NOT NULL;')" = "0"




# Restart PostgreSQL
sudo systemctl restart postgresql

# Verify PostgreSQL is accepting connections
pg_isready -h "$DATA_IP" -p 5432 -U postgres -d postgres

# Verify active listening address
test "$(sudo -u postgres psql -X -Atqc \
    'SHOW listen_addresses;')" = "*"

# Verify SQL execution
test "$(sudo -u postgres psql -X -Atqc 'SELECT 1;')" = "1"

echo "PostgreSQL local health checks successful."

REMOTE


echo "Data server configuration completed."
echo "Redis and PostgreSQL local checks passed."



#================================================================
                    #Worker server deployment 
#================================================================

echo "Installing .NET SDK on the Worker server..."

ssh -F ssh_config votingapp-worker bash -s <<'REMOTE'

set -euo pipefail

# Update package lists
sudo apt-get update

# Install .NET 10 SDK
sudo apt-get -o DPkg::Lock::Timeout=120 install -y \
    dotnet-sdk-10.0 redis-tools

# Verify .NET SDK installation
DOTNET_VERSION=$(dotnet --version)

echo "Installed .NET version: $DOTNET_VERSION"

# Confirm the installed major version is 10
test "${DOTNET_VERSION%%.*}" = "10"

REMOTE

echo ".NET SDK installation successful."

# Transfer Worker application source code
echo "Transferring Worker source code..."

scp -F ssh_config -r worker/ votingapp-worker:/home/ubuntu/

echo "Worker source code transferred."

# Build and publish Worker application
echo "Building Worker application..."

ssh -F ssh_config votingapp-worker bash -s <<'REMOTE'

set -euo pipefail

# Navigate to the application source directory
cd "$HOME/worker"

# Restore NuGet dependencies
dotnet restore

# Build and publish the application
dotnet publish --no-restore -c Release -o "$HOME/worker-publish"

# Verify published application exists
test -s "$HOME/worker-publish/Worker.dll"

echo "Worker application published successfully."

REMOTE

# Prepare Worker service user and application directory
echo "Preparing Worker service account and application files..."

ssh -F ssh_config votingapp-worker bash -s <<'REMOTE'

set -euo pipefail

# Create dedicated service user if missing
if ! id votingapp-worker > /dev/null 2>&1; then
    sudo useradd \
        --system \
        --user-group \
        --create-home \
        --home-dir /var/lib/votingapp-worker \
        --shell /usr/sbin/nologin \
        votingapp-worker
fi

# Verify service user
id votingapp-worker

# Stop the existing service before updating files
if sudo systemctl is-active --quiet worker.service; then
    sudo systemctl stop worker.service
fi

# Create permanent application directory
sudo mkdir -p /opt/votingapp/worker

# Copy published application
sudo cp -a "$HOME/worker-publish/." /opt/votingapp/worker/

# Configure ownership and permissions
sudo chown -R root:root /opt/votingapp/worker
sudo chmod -R a+rX,go-w /opt/votingapp/worker

# Verify service user can read the application
sudo -u votingapp-worker test -r /opt/votingapp/worker/Worker.dll

# Verify .NET executable path
test -x /usr/bin/dotnet

echo "Worker service account and application files prepared."

REMOTE

# Generate Worker environment file
echo "Configuring Worker environment variables..."

printf 'REDIS_HOST=%s\nDB_HOST=%s\nDB_USERNAME=postgres\nDB_NAME=postgres\nDB_PASSWORD=%s\n' \
    "$DATA_PRIVATE_IP" "$DATA_PRIVATE_IP" "$DB_PASSWORD" |
    ssh -T -F ssh_config votingapp-worker \
    "sudo -n install -d -m 700 /etc/votingapp &&
     sudo -n sh -c 'umask 077; cat > /etc/votingapp/worker.env && chmod 600 /etc/votingapp/worker.env'"

echo "Worker environment file created successfully."

# Transfer Worker systemd unit
echo "Transferring Worker systemd unit..."

scp -F ssh_config systemd/worker.service \
    votingapp-worker:/home/ubuntu/worker.service

# Install and start Worker systemd service
echo "Installing Worker systemd service..."

ssh -F ssh_config votingapp-worker bash -s <<'REMOTE'

set -euo pipefail

# Install systemd unit
sudo install -m 644 "$HOME/worker.service" \
    /etc/systemd/system/worker.service

# Validate the unit file
sudo systemd-analyze verify /etc/systemd/system/worker.service

# Reload systemd unit definitions
sudo systemctl daemon-reload

# Enable and start Worker
sudo systemctl enable --now worker.service

echo "Worker systemd service started."

REMOTE

# Worker health check
echo "Verifying Worker service..."

ssh -F ssh_config votingapp-worker bash -s -- "$DATA_PRIVATE_IP" <<'REMOTE'

set -euo pipefail

DATA_IP="$1"

# Check Redis connectivity
test "$(timeout 10 redis-cli -h "$DATA_IP" -p 6379 ping)" = "PONG"

echo "Worker can reach Redis."

# Wait for Worker readiness
for attempt in {1..30}; do

    if sudo systemctl is-active --quiet worker.service; then

        INVOCATION_ID=$(sudo systemctl show \
            -p InvocationID --value worker.service)

        LOGS=$(sudo journalctl \
            "_SYSTEMD_INVOCATION_ID=$INVOCATION_ID" \
            --no-pager -o cat)

        if grep -Fq "Connected to db" <<< "$LOGS"; then
            echo "Worker health check passed."
            exit 0
        fi

    fi

    echo "Waiting for Worker readiness..."
    sleep 2

done

echo "ERROR: Worker health check failed." >&2

sudo journalctl -u worker.service -n 30 --no-pager

exit 1

REMOTE


#=====================================================================
                    # Web server - Vote application deployment
#======================================================================

echo "Installing Python tools on the web server..."

ssh -F ssh_config votingapp-web bash -s <<'REMOTE'

set -euo pipefail

# Update package lists
sudo apt-get update

# Install Python and supporting tools
sudo apt-get -o DPkg::Lock::Timeout=120 install -y \
    python3 python3-pip python3-venv curl redis-tools

# Verify Python installation
python3 --version

echo "Python tools installed successfully."

REMOTE

# Transfer Vote application source code
echo "Transferring Vote source code..."

scp -F ssh_config -r vote/ votingapp-web:/home/ubuntu/

echo "Vote source code transferred successfully."

# Prepare Vote service user and application directory
echo "Preparing Vote service account and application files..."

ssh -F ssh_config votingapp-web bash -s <<'REMOTE'

set -euo pipefail

# Create dedicated Vote service user if missing
if ! id votingapp-vote > /dev/null 2>&1; then
    sudo useradd \
        --system \
        --user-group \
        --create-home \
        --home-dir /var/lib/votingapp-vote \
        --shell /usr/sbin/nologin \
        votingapp-vote
fi

# Verify dedicated user
id votingapp-vote

# Stop existing Vote service before updating files
if sudo systemctl is-active --quiet vote.service; then
    sudo systemctl stop vote.service
fi

# Create permanent application directory
sudo mkdir -p /opt/votingapp/vote

# Copy application source code
sudo cp -a "$HOME/vote/." /opt/votingapp/vote/

# Allow the deployment user to install dependencies
sudo chown -R ubuntu:ubuntu /opt/votingapp/vote

# Navigate to permanent application directory
cd /opt/votingapp/vote

# Create Python virtual environment
python3 -m venv .venv

# Install dependencies inside the virtual environment
.venv/bin/python -m pip install -r requirements.txt

# Verify Gunicorn installation
.venv/bin/gunicorn --version

# Protect deployed application files
sudo chown -R root:root /opt/votingapp/vote
sudo chmod -R a+rX,go-w /opt/votingapp/vote

# Verify service user can execute Gunicorn
sudo -u votingapp-vote test -x /opt/votingapp/vote/.venv/bin/gunicorn

echo "Vote application and virtual environment prepared successfully."

REMOTE

# Generate Vote environment file
echo "Configuring Vote environment variables..."

printf 'REDIS_HOST=%s\nREDIS_PORT=6379\n' \
    "$DATA_PRIVATE_IP" |
    ssh -T -F ssh_config votingapp-web \
    "sudo -n install -d -m 700 /etc/votingapp &&
     sudo -n sh -c 'umask 077; cat > /etc/votingapp/vote.env && chmod 600 /etc/votingapp/vote.env'"

echo "Vote environment file created successfully."

# Transfer Vote systemd unit
echo "Transferring Vote systemd service..."

scp -F ssh_config systemd/vote.service \
    votingapp-web:/home/ubuntu/vote.service

echo "Vote systemd service transferred successfully."

# Install and start Vote systemd service
echo "Installing Vote systemd service..."

ssh -F ssh_config votingapp-web bash -s <<'REMOTE'

set -euo pipefail

# Install the unit file
sudo install -m 644 \
    /home/ubuntu/vote.service \
    /etc/systemd/system/vote.service

# Verify the unit file
sudo systemd-analyze verify /etc/systemd/system/vote.service

# Reload systemd configuration
sudo systemctl daemon-reload

# Enable and start Vote
sudo systemctl enable --now vote.service

echo "Vote systemd service installed and started."

REMOTE

# Verify Vote application health
echo "Checking Vote application health..."

ssh -F ssh_config votingapp-web bash -s -- "$DATA_PRIVATE_IP" <<'REMOTE'

set -euo pipefail

DATA_IP="$1"

# Verify Redis connectivity from the web server
test "$(timeout 10 redis-cli -h "$DATA_IP" -p 6379 ping)" = "PONG"

echo "Redis connectivity verified."

# Wait for the Vote application to become healthy
for attempt in $(seq 1 30); do

    if sudo systemctl is-active --quiet vote.service &&
       curl -fsS --max-time 5 http://127.0.0.1:80/ > /dev/null; then

        # Verify the application runs as the dedicated user
        PID=$(systemctl show -p MainPID --value vote.service)

        PROCESS_UID=$(awk '/^Uid:/ {print $2}' "/proc/$PID/status")

        test "$PROCESS_UID" = "$(id -u votingapp-vote)"

        echo "Vote application is healthy."
        echo "Vote application is running as votingapp-vote."

        exit 0
    fi

    echo "Waiting for Vote application: attempt $attempt/30"
    sleep 2

done

# Display logs if the application fails its health check
sudo journalctl -u vote.service -n 50 --no-pager

exit 1

REMOTE

echo "Vote application deployment completed successfully."

#==========================================================================     
                # Web Server - Result application deployment
#==========================================================================

# Install Node.js on the web server
echo "Installing Node.js on the web server..."

ssh -F ssh_config votingapp-web bash -s <<'REMOTE'

set -euo pipefail

# Install tools required for downloading and extracting Node.js
sudo apt-get install -y curl xz-utils

# Define Node.js version and installation paths
NODE_VERSION="v26.15.0"
NODE_ARCHIVE="node-${NODE_VERSION}-linux-x64.tar.xz"
NODE_DIR="/opt/nodejs/node-${NODE_VERSION}-linux-x64"

# Verify server architecture
test "$(uname -m)" = "x86_64"

# Install Node.js only if the required version is missing
if [ ! -x "$NODE_DIR/bin/node" ] ||
   [ "$("$NODE_DIR/bin/node" --version)" != "$NODE_VERSION" ]; then

    # Create a temporary download directory
    TEMP_DIR=$(mktemp -d)
    trap 'rm -rf "$TEMP_DIR"' EXIT

    cd "$TEMP_DIR"

    # Download Node.js and checksum file
    curl -fsSLO "https://nodejs.org/dist/${NODE_VERSION}/${NODE_ARCHIVE}"
    curl -fsSLO "https://nodejs.org/dist/${NODE_VERSION}/SHASUMS256.txt"

    # Verify downloaded archive
    grep -F "  $NODE_ARCHIVE" SHASUMS256.txt | sha256sum -c -

    # Extract Node.js into the installation directory
    sudo mkdir -p /opt/nodejs
    sudo tar --no-same-owner -xJf "$NODE_ARCHIVE" -C /opt/nodejs

fi

# Make Node.js and npm available system-wide
sudo ln -sfnT "$NODE_DIR/bin/node" /usr/local/bin/node
sudo ln -sfnT "$NODE_DIR/bin/npm" /usr/local/bin/npm

# Verify installation
test "$(/usr/local/bin/node --version)" = "$NODE_VERSION"

/usr/local/bin/node --version
/usr/local/bin/npm --version

echo "Node.js installation successful."

REMOTE

# Transfer Result application source code
echo "Transferring Result application..."

scp -r -F ssh_config result/ \
    votingapp-web:/home/ubuntu/

echo "Result source code transferred successfully."

# Prepare Result application
echo "Preparing Result application..."

ssh -F ssh_config votingapp-web bash -s <<'REMOTE'

set -euo pipefail

# Create dedicated service user if missing
if ! id votingapp-result > /dev/null 2>&1; then
    sudo useradd \
        --system \
        --user-group \
        --create-home \
        --home-dir /var/lib/votingapp-result \
        --shell /usr/sbin/nologin \
        votingapp-result
fi

# Stop existing service before updating the application
if sudo systemctl is-active --quiet result.service; then
    sudo systemctl stop result.service
fi

# Prepare application directory
sudo mkdir -p /opt/votingapp/result

# Copy application source code
sudo cp -a "$HOME/result/." /opt/votingapp/result/

# Temporarily allow ubuntu to install dependencies
sudo chown -R ubuntu:ubuntu /opt/votingapp/result

cd /opt/votingapp/result

# Install dependencies from the lock file
/usr/local/bin/npm ci

# Verify application files
test -f server.js
test -d node_modules

# Protect application files
sudo chown -R root:root /opt/votingapp/result
sudo chmod -R a+rX,go-w /opt/votingapp/result

# Verify the service user can read the application
sudo -u votingapp-result test -r /opt/votingapp/result/server.js

echo "Result application prepared successfully."

REMOTE

# Generate Result environment file
echo "Configuring Result environment variables..."

printf 'PORT=8080\nPG_HOST=%s\nPG_PORT=5432\nPG_USER=postgres\nPG_DATABASE=postgres\nPG_PASSWORD=%s\n' \
    "$DATA_PRIVATE_IP" "$DB_PASSWORD" |
    ssh -T -F ssh_config votingapp-web \
    "sudo -n install -d -m 700 /etc/votingapp &&
     sudo -n sh -c 'umask 077; cat > /etc/votingapp/result.env && chmod 600 /etc/votingapp/result.env'"

echo "Result environment file created successfully."
# Transfer Result systemd unit
echo "Transferring Result systemd service..."

scp -F ssh_config systemd/result.service \
    votingapp-web:/home/ubuntu/result.service

echo "Result systemd service transferred successfully."

# Install and start Result systemd service
echo "Installing Result systemd service..."

ssh -F ssh_config votingapp-web bash -s <<'REMOTE'

set -euo pipefail

# Install the unit file
sudo install -m 644 \
    /home/ubuntu/result.service \
    /etc/systemd/system/result.service

# Verify the unit file
sudo systemd-analyze verify /etc/systemd/system/result.service

# Reload systemd configuration
sudo systemctl daemon-reload

# Enable and start Result
sudo systemctl enable --now result.service

echo "Result systemd service installed and started."

REMOTE

# Verify Result application health
echo "Checking Result application health..."

ssh -F ssh_config votingapp-web bash -s <<'REMOTE'

set -euo pipefail

# Wait for the Result application to become healthy
for attempt in $(seq 1 30); do

    if sudo systemctl is-active --quiet result.service &&
       curl -fsS --max-time 5 http://127.0.0.1:8080/ > /dev/null; then

        # Verify the application runs as the dedicated user
        PID=$(systemctl show -p MainPID --value result.service)

        PROCESS_UID=$(awk '/^Uid:/ {print $2}' "/proc/$PID/status")

        test "$PROCESS_UID" = "$(id -u votingapp-result)"

        echo "Result application HTTP check passed."
        echo "Result application is running as votingapp-result."

        exit 0
    fi

    echo "Waiting for Result application: attempt $attempt/30"
    sleep 2

done

# Display logs if the health check fails
sudo journalctl -u result.service -n 50 --no-pager

exit 1

REMOTE

# Verify PostgreSQL connectivity from the web server
echo "Checking Result database connectivity..."

ssh -F ssh_config votingapp-web bash -s <<'REMOTE'

set -euo pipefail

sudo systemd-run --quiet --wait --pipe --collect \
    --property=User=votingapp-result \
    --property=WorkingDirectory=/opt/votingapp/result \
    --property=EnvironmentFile=/etc/votingapp/result.env \
    --property=RuntimeMaxSec=20s \
    /usr/local/bin/node -e '
        const { Client } = require("pg");

        const client = new Client({
            host: process.env.PG_HOST,
            port: Number(process.env.PG_PORT),
            user: process.env.PG_USER,
            password: process.env.PG_PASSWORD,
            database: process.env.PG_DATABASE,
            connectionTimeoutMillis: 10000
        });

        async function check() {
            try {
                await client.connect();
                await client.query("SELECT 1");
                console.log("PostgreSQL connectivity verified.");
            } finally {
                await client.end();
            }
        }

        check().catch(() => {
            console.error("PostgreSQL connectivity check failed.");
            process.exitCode = 1;
        });
    '

REMOTE

echo "Result application deployment completed successfully."



unset DB_PASSWORD