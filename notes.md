Day 1- Monday 14 Dec
Objective: To understand the project and scribble the concept. Prepare the AWS infrastructure using Terraform

What has been accomplished so far?
-Initial Terraform files configuration completed.
-Faced issues in writing configuration for keypair.tf and which algorithm to use: ED25519 or rsa
-First day challenge was understanding how seperate infrastructure components work together.

What is plan for tomorrow?
creating S3 bucket and enabling versioning and state locking
testing ssh access to all three servers
testing outbound internet access from private servers
later in the afternoon, working on manual applicaiton deployment part
like installing reddis, postgresql on data server

Learning: EC2 instance sizing

I reviewed the project requirements and learned that I must justify my instance type choices.

The worker needs more memory for .NET compilation. The data server needs memory and disk for Redis and PostgreSQL. The web server is lightweight, but I need to monitor memory usage because it runs two applications.


1. Monday — Infrastructure configuration
   All seven initial Terraform files configured and validated.
2. Tuesday — Infrastructure provisioning and manual deployment
   S3, Terraform apply, SSH, Redis, PostgreSQL, .NET, Python and Node.js.
3. Wednesday — Complete deployment, systemd and automation
   Dedicated service users, five systemd services, health checks and deploy.sh.
4. Thursday — Testing and documentation
   Idempotency, reboot testing, destroy and rebuild, README and architecture diagram.
5. Friday — Presentation
   Live voting demonstration, technical explanation and final teardown verification.


sudo grep -E '^(bind|protected-mode|port)' /etc/redis/redis.conf 
this is to check where exactly resis is listening to. right now redis is expected to accpet only local coneections. we need to make it listen on its private network interface as well

for automation in deploy.sh script we need 


sudo sed -i "s/^bind .*/bind 127.0.0.1 ${DATA_IP}/" /etc/redis/redis.conf

sudo sed -i 's/^protected-mode yes/protected-mode no/' /etc/redis/redis.conf

sudo systemctl enable --now redis-server

sudo systemctl restart redis-server

Day 2: Tuesday

Problem: PostgreSQL reported an invalid configuration at line 60 of postgresql.conf.

Root cause: Incorrect quotation marks in the listen_addresses setting.

Solution: Placed both addresses inside a single quoted, comma-separated string.

Lesson learned: Different services have different configuration syntax. Always verify configuration changes and read error messages carefully.

Day 3 — Application Deployment & Data Tier Automation
What I completed
- Automated IP retrieval, SSH configuration, and Redis and PostgreSQL setup using Terraform outputs and Bash.
- Configured database password storage outside Git and successfully tested infrastructure recreation.
- Manually deployed Worker (.NET), Vote (Python/Gunicorn), and Result (Node.js).
- Used SSH port forwarding to access the Vote application without opening additional ports.
- Successfully tested the end-to-end voting process and verified votes in PostgreSQL.
- Created a dedicated Worker user and prepared its systemd unit.
What I learned
- Bash scripting, idempotency, and dynamic configuration.
- SDKs, runtimes, dependency management, and environment variables.
- Secure credential handling, privileged ports, and SSH tunneling.
- Differences between service health checks and end-to-end testing.

Tomorrow's plan
- Configure all applications as systemd services with dedicated users.
- Enable non-root access to port 80 using Linux capabilities.
- Automate the remaining manual deployment steps in deploy.sh.
- Test deployment repeatability, idempotency, and automatic service startup after reboot.