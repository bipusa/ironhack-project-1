# Project : Voting App on Three AWS Servers — Automated Deployment

## Project Overview

This is my first project as part of the Ironhack DevOps
and Cloud Engineering Bootcamp.

The goal of this project was to implement what I learned during the first two weeks of the bootcamp by deploying a voting application across three AWS EC2 instances using Terraform for Infrastructure as Code (IaC), Bash for deployment automation, and systemd for service management.

The application is a simple interface that allows users to vote for Cats or Dogs and see the voting results in real time.

This infrastructure is designed to separate public-facing applications from private backend services, restrict network access using security groups, and provide a reproducible deployment process.

**Note:** The application source code was provided as part of the project and has not been modified. Application configuration is managed externally through environment variables.

## Project Objectives


- Provision AWS infrastructure using Terraform.
- Design a VPC with one public subnet and two private subnets.
- Configure a NAT Gateway with an Elastic IP to provide outbound internet access to private EC2 instances.
- Control network access using AWS security groups.
- Access private EC2 instances through an SSH jump host.
- Store and manage Terraform state remotely using Amazon S3.
- Automate application installation, configuration and deployment using Bash.
- Manage application services using systemd.
- Run each application under a dedicated non-root user for better security.
- Verify end-to-end application functionality, deployment repeatability and automatic service startup after reboots.
- Document the infrastructure setup, application deployment and teardown process.

## Architecture

The infrastructure is deployed in the AWS `us-east-1` region using a single VPC with one public subnet and two private subnets.

The application runs across three EC2 instances:

- **Web Server (Public Subnet):** Hosts the Vote and Result applications and also acts as an SSH jump host to access the private servers.
- **Worker Server (Private Subnet):** Processes incoming votes from Redis and stores them in PostgreSQL.
- **Data Server (Private Subnet):** Hosts Redis for queuing incoming votes and PostgreSQL for persistent data storage.

An Internet Gateway provides internet connectivity to the public subnet, while a NAT Gateway with an Elastic IP allows the private servers to download packages and install dependencies without having their own public IP addresses.

Security groups control communication between the servers, ensuring that only the required ports and connections are allowed.

All three servers communicate internally using their private IP addresses.

![AWS Voting Application Architecture](docs/architecture.png)

## Technology Stack

| Technology | Purpose |
|------------|---------|
| AWS | Cloud infrastructure hosting |
| Terraform | Infrastructure provisioning and management |
| Amazon S3 | Remote Terraform state storage |
| Ubuntu | Operating system for the EC2 instances |
| Bash | Automated application deployment |
| systemd | Service management and automatic startup |
| Python, Flask and Gunicorn | Vote application |
| .NET | Background worker for processing votes |
| Node.js | Result application |
| Redis | Temporary queue for incoming votes |
| PostgreSQL | Persistent storage of voting data |
| SSH and ProxyJump | Secure access to public and private servers |

## Infrastructure Design

### EC2 Instance Selection

Each EC2 instance was selected based on the workload it needs to support.

| Server | Instance Type | Services |
|--------|---------------|----------|
| Web Server | t3.micro | Vote and Result |
| Worker Server | t3.medium | .NET Worker |
| Data Server | t3.small | Redis and PostgreSQL |

I selected a larger instance for the worker server because building and running the .NET application requires more resources. The web server runs two relatively lightweight applications, while the data server requires additional memory for Redis and PostgreSQL.

### Network Configuration

| Network | CIDR Block |
|---------|------------|
| VPC | 10.0.0.0/16 |
| Public subnet | 10.0.1.0/24 |
| Worker private subnet | 10.0.2.0/24 |
| Data private subnet | 10.0.3.0/24 |

The public subnet routes internet traffic through an Internet Gateway, while the private subnets use a NAT Gateway for outbound internet connectivity.

## Security Configuration

Separate security groups are assigned to each EC2 instance to restrict incoming traffic to the required connections.

### Inbound Security Group Rules

| Destination | Port | Allowed Source | Purpose |
|-------------|------|----------------|---------|
| Web Server | 80 | Internet | Vote application |
| Web Server | 8080 | Internet | Result application |
| Web Server | 22 | My public IP (/32) | SSH |
| Worker Server | 22 | Web security group | SSH via jump host |
| Data Server | 22 | Web security group | SSH via jump host |
| Data Server | 6379 | Web and Worker security groups | Redis |
| Data Server | 5432 | Web and Worker security groups | PostgreSQL |

Redis and PostgreSQL are not directly accessible from the internet. Access is restricted through AWS security groups.

### Additional Security Measures

- IMDSv2 is required on all EC2 instances.
- Services run under dedicated non-root users.
- SSH private keys and Terraform state files are excluded from Git.
- The database password is stored outside the repository.
- Environment files are protected with restricted permissions.
- Terraform remote state is encrypted and versioned in Amazon S3.

## Repository Structure

| Path | Description |
|------|-------------|
| `terraform/` | AWS infrastructure configuration |
| `deploy.sh` | Automated installation and deployment script |
| `systemd/` | Custom application service unit files |
| `vote/` | Python voting application |
| `worker/` | .NET background worker |
| `result/` | Node.js result application |
| `docs/` | Architecture diagram and project screenshots |
| `verify-teardown.sh` | AWS resource cleanup verification |
| `.lab/handle.sh` | Student handle identification |
| `README.md` | Project documentation |

## Prerequisites

Before starting the deployment, make sure the following tools and requirements are available:

- An AWS account with the required permissions
- AWS CLI configured with valid credentials
- Terraform version 1.10 or later
- Git
- Bash
- Python 3
- SSH and SCP
- curl and OpenSSL
- A Linux environment

I worked on this project using Ubuntu through WSL on Windows and used Visual Studio Code for writing and managing the Terraform configuration and deployment scripts.

### Verify the Environment

Before provisioning the infrastructure, I checked that my AWS credentials and Terraform installation were working.

```bash
aws sts get-caller-identity
terraform version
aws --version
```
## Getting Started

This is my first project as part of the Ironhack DevOps and Cloud Engineering Bootcamp.

```bash
cd ~
git clone https://github.com/bipusa/ironhack-project-1
cd ironhack-project-1
```

I worked inside the WSL Linux filesystem to avoid issues with Linux file permissions, especially when working with SSH private keys.

## Terraform Remote State

At the beginning of the project, I worked with local Terraform state while building and testing the infrastructure.

Later, I migrated the state to Amazon S3 to manage it remotely rather than keeping it only on my local machine.

I enabled versioning to retain previous versions of the state, encryption to protect the stored data, and state locking to prevent conflicting Terraform operations.

### 1. Prepare the S3 Bucket

Before initializing Terraform, an S3 bucket must exist.

Configure the AWS region and generate the bucket name using your student handle and AWS account ID.

```bash
export AWS_DEFAULT_REGION=us-east-1

HANDLE=$(bash .lab/handle.sh)

ACCOUNT_ID=$(aws sts get-caller-identity \
    --query Account --output text)

BUCKET_NAME="votingapp-tfstate-${HANDLE}-${ACCOUNT_ID}"

echo "$BUCKET_NAME"
```

If the bucket does not already exist, create it through the AWS Management Console with the following configuration:

| Setting | Configuration |
|---------|---------------|
| Bucket name | Generated bucket name |
| Region | us-east-1 |
| Block public access | Enabled |
| Bucket versioning | Enabled |
| Encryption | SSE-S3 (AES-256) |

I also added the required resource tags so that the teardown verification script could identify my resources.

| Key | Value |
|-----|-------|
| Project | votingapp |
| student | Your student handle |

### 2. Initialize Terraform

Once the S3 bucket is available, initialize Terraform using the remote backend configuration.

```bash
terraform -chdir=terraform init \
    -backend-config="bucket=$BUCKET_NAME" \
    -backend-config="region=$AWS_DEFAULT_REGION"
```

The backend configuration in `providers.tf` already enables encryption and state locking.

When I migrated my existing local state to S3, I used `terraform init` with the `-migrate-state` option.
This is not required for a fresh deployment.

## Configure Terraform Variables

I used Terraform variables to make the infrastructure configurable instead of hardcoding values directly into the resource definitions.

First, retrieve your current public IP address.

```bash
curl https://checkip.amazonaws.com
```

Create a file named `terraform.tfvars` inside the `terraform/` directory with the following configuration.

```hcl
vpc_cidr             = "10.0.0.0/16"
my_ip                = "YOUR_PUBLIC_IP/32"
web_instance_type    = "t3.micro"
worker_instance_type = "t3.medium"
data_instance_type   = "t3.small"
```

Replace `YOUR_PUBLIC_IP` with your actual public IP address.

I restricted SSH access to my own IP address instead of allowing SSH connections from the entire internet.

The AWS region is defined in `variables.tf` and defaults to `us-east-1`.

The `terraform.tfvars` file is excluded from Git.

## Prepare the Database Password

The original application uses a default database password.
As an additional security measure, I configured a stronger password without modifying the application source code.

The password is stored outside the Git repository and is loaded by the deployment script.

Create the configuration directory.

```bash
mkdir -p "$HOME/.config/votingapp"
chmod 700 "$HOME/.config/votingapp"
```

Generate a password if one does not already exist.

```bash
if [ ! -e "$HOME/.config/votingapp/db_password" ]; then
    (umask 077; openssl rand -hex 32 > "$HOME/.config/votingapp/db_password")
fi

chmod 600 "$HOME/.config/votingapp/db_password"
```

The deployment script uses this password to configure PostgreSQL and generate the environment files required by the Worker and Result applications.

Keeping the password outside the repository also allows me to reuse it when destroying and rebuilding the infrastructure without committing it to Git.

## Provision the Infrastructure

Once the Terraform backend and variables are configured, validate the Terraform configuration.

```bash
terraform -chdir=terraform fmt -check -recursive

terraform -chdir=terraform validate
```

Review the resources that Terraform plans to create.

```bash
terraform -chdir=terraform plan
```

During a fresh deployment of my project, Terraform planned to create 21 resources.

After reviewing the plan, provision the infrastructure.

```bash
terraform -chdir=terraform apply
```

Review the proposed changes and confirm the operation.

Once the infrastructure has been created successfully, retrieve the Terraform outputs.

```bash
terraform -chdir=terraform output
```

The outputs provide the public and private IP addresses of the EC2 instances and the URLs for the Vote and Result applications.

Terraform also generates the SSH private key required to access the servers.

## Automated Application Deployment

Initially, I installed and configured each service manually to understand its dependencies, configuration and communication with the other servers.

After successfully testing the complete voting workflow, I automated the installation and configuration process using a Bash deployment script.

Run the deployment script from the root of the repository.

```bash
chmod +x deploy.sh
./deploy.sh
```

The deployment script performs the following operations:

1. Retrieves server IP addresses from Terraform outputs.
2. Loads the database password from the local configuration file.
3. Generates the SSH configuration for public and private servers.
4. Waits for the servers to become accessible through SSH.
5. Installs and configures Redis and PostgreSQL on the data server.
6. Installs .NET and deploys the Worker application.
7. Deploys the Python Vote application using a virtual environment.
8. Installs Node.js and deploys the Result application.
9. Generates environment files for application configuration.
10. Installs, enables and starts the custom systemd services.
11. Performs health checks to verify successful deployment.

The script uses Bash strict mode. Therefore, it stops if a required deployment operation fails.

I also tested the script by executing it twice on the same infrastructure to verify that existing configuration, services and voting data were preserved. This showcases idempotency.

### Access the Application

After successful deployment, retrieve the application URLs. Run the following commands.

```bash
terraform -chdir=terraform output -raw vote_url

terraform -chdir=terraform output -raw result_url
```

Open the URLs in a browser, cast a vote and verify that the voting results are updated.

## SSH Access to the Servers

Since the worker and data servers are located in private subnets, they cannot be accessed directly from my laptop.

I configured the web server as an SSH jump host and used ProxyJump to connect securely to the private servers.

The deployment script automatically generates an `ssh_config` file using the IP addresses retrieved from Terraform outputs.

### Connect to the Web Server

```bash
ssh -F ssh_config votingapp-web
```

### Connect to the Worker Server

```bash
ssh -F ssh_config votingapp-worker
```

### Connect to the Data Server

```bash
ssh -F ssh_config votingapp-data
```

Using an SSH configuration file simplified the connection process and removed the need to manually provide IP addresses and private key paths every time I connected to a server.

### Note: The SSH configuration and private key are excluded from Git.

After destroying and recreating the infrastructure, the deployment script generates the SSH configuration again using the new IP addresses. If verified replacement servers have different host keys, remove the old project-specific
`known_hosts` file before connecting to the new servers.

## Testing and Verification

After completing the deployment automation, I performed several tests to verify that the infrastructure and application were working as expected.

### End-to-End Application Test

I accessed the Vote and Result applications through the web browser, cast votes and verified that the results updated successfully.

I also queried PostgreSQL to confirm that the votes were stored in the database.

```bash
ssh -F ssh_config votingapp-data \
    "sudo -u postgres psql -c 'SELECT vote, COUNT(*) FROM votes GROUP BY vote;'"
```

This confirmed that the five services were communicating successfully across the three EC2 instances.

### Systemd Service Verification

I verified that all five services were running using
systemd.

Web server:

```bash
ssh -F ssh_config votingapp-web \
    'systemctl is-active vote.service result.service'
```

Worker server:

```bash
ssh -F ssh_config votingapp-worker \
    'systemctl is-active worker.service'
```

Data server:

```bash
ssh -F ssh_config votingapp-data \
    'systemctl is-active redis-server.service postgresql@16-main.service'
```

All five services returned an active status.

### Idempotency Test

I executed the deployment script twice on the same infrastructure to verify that it could handle existing packages, users, configuration files and services.

```bash
./deploy.sh
```

The second deployment completed successfully, and the existing voting data was preserved.

### Reboot Test

I rebooted each EC2 instance individually and verified that the services started automatically without running the deployment script again.

After each reboot, I checked the boot ID, service status and application functionality.

The voting application continued to work successfully after all three servers were rebooted.

## Project Screenshots

### Vote Application

The voting interface allows users to choose between Cats and Dogs.

![Vote Application](docs/screenshots/vote_page.png)

### Result Application

Voting results are displayed in real time.

![Result Application](docs/screenshots/results.png)

### AWS Infrastructure

The three EC2 instances running the application.

![AWS EC2 Instances](docs/screenshots/ec2_instances.png)

### Automated Deployment

Successful execution of the deployment script and health checks.

![Deployment Verification](docs/screenshots/deployment.png)

### Systemd Services

Verification of the running application and database services.

![Systemd Services](docs/screenshots/systemd-services.png)

## Challenges and Solutions

Throughout this project, I encountered several challenges that helped me better understand infrastructure, networking, Linux and application deployment.

### Redis Protected Mode

While testing communication between the worker and data servers, I encountered a connection error because Redis was running in protected mode.

After investigating the Redis configuration, I understood that it was preventing connections from other servers.

For this lab, I disabled protected mode and configured Redis to accept connections from the application servers.

Network access remained restricted through AWS security groups and the private subnet.

### PostgreSQL Configuration

Initially, PostgreSQL was only listening locally.

I learned how `postgresql.conf` controls listening addresses and how `pg_hba.conf` controls client authentication.

After configuring both files, I successfully connected to PostgreSQL from the other servers and verified that the application could store and retrieve voting data.

### Running Applications as Non-Root Users

I learned that Linux restricts binding to privileged ports below 1024 under its default configuration.

Since the Vote application runs on port 80, I used the CAP_NET_BIND_SERVICE capability in its systemd unit instead of running the application as root.

The Result application runs on port 8080 and does not require this additional capability.

### Application Configuration

The original applications expected Redis and PostgreSQL to be available through default hostnames.

Instead of modifying the application source code, I used environment variables to provide the correct server addresses, database credentials and application ports.

### Deployment Automation

Initially, I installed and configured the services manually to understand how each component worked.

Once everything was working, I converted those manual steps into a Bash deployment script.

During this process, I learned how to handle existing users, installed packages, configuration files and services so that the deployment script could be executed repeatedly without breaking the application.

## Lessons Learned

This project helped me connect the individual concepts I learned during the first two weeks of the bootcamp.

Before starting the project, I understood Terraform, Linux, AWS networking and Bash as separate topics.Building this application helped me understand how these technologies work together in a real infrastructure.

Some of my key learnings were:

- Infrastructure provisioning and application deployment are two different responsibilities.
- A server can be running while the application hosted on it is not functioning correctly.
- Security groups, routing tables and application configurations must work together.
- Environment variables allow applications to be configured without modifying their source code.
- Systemd helps manage applications independently of an active SSH session.
- Automation should be tested by running it more than once.
- Documentation is important for reproducing infrastructure and sharing knowledge with other engineers.
- Destroying and rebuilding infrastructure is an important part of validating Infrastructure as Code.

The biggest achievement for me was moving from manually configuring three servers to deploying the entire application using Terraform and a single deployment script.

## Known Limitations

This project was designed as a learning environment rather than a production deployment.

Redis and PostgreSQL use their package-provided systemd units, while the three application services use custom units.

All five services successfully passed reboot testing. However, aligning the Redis and PostgreSQL restart policies with Restart=on-failure remains outstanding.

For this lab, Redis protected mode was disabled and the database services were configured to accept connections through their private network. Access is restricted using AWS security groups.

For production, I would introduce Redis authentication, more restrictive listening addresses, separate database users with limited permissions, HTTPS and additional
monitoring.

## Infrastructure Teardown

Since AWS resources can generate ongoing charges, I destroy the infrastructure when it is no longer needed.

Review the resources that will be destroyed.

```bash
terraform -chdir=terraform plan -destroy
```

Destroy the infrastructure.

```bash
terraform -chdir=terraform destroy
```

Confirm the operation after reviewing the proposed changes.

Destroying the infrastructure also removes the application servers and their locally stored voting data.

### Final Resource Cleanup

After destroying the infrastructure, verify that Terraform no longer tracks any managed resources.

```bash
terraform -chdir=terraform state list
```

For the final project teardown, empty and delete the manually created S3 backend bucket once the Terraform state is no longer required.

Since versioning is enabled, all stored object versions and delete markers must be removed.

Run the teardown verification script:

```bash
./verify-teardown.sh
```

The expected result after complete cleanup is:

```text
TEARDOWN VERIFIED
```

### Note: 

During development, I retained my S3 state bucket after running terraform destroy so that I could reuse the remote backend when rebuilding the infrastructure. I noticed that the teardown verification script reported a failure because the S3 bucket was still present and carried the required Project and student tags.This helped me understand the difference between Terraform-managed resources and resources created manually outside Terraform.
