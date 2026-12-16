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

# Load database password
DB_PASSWORD=$(cat .secrets/db_password)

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

# Generate SSH configuration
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

# Install and configure Redis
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

# Install and configure PostgreSQL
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

echo "=========================================="
echo "Data server configuration completed."
echo "Redis and PostgreSQL local checks passed."






unset DB_PASSWORD