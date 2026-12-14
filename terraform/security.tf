# The firewall: one security group per machine (web-server, worker-server, data-server).
resource "aws_security_group" "web_sg" {
  name_prefix = "votingapp-web-sg-"
  description = "Security group for the web server"
  vpc_id      = aws_vpc.this.id
  tags = {
    Name = "votingapp-web-sg"
  }

  ingress {
    description = "Allow HTTP traffic"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Allow SSH traffic from my IP"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip]
  }

  ingress {
    description = "Allow Result application traffic"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "worker_sg" {
  name_prefix = "votingapp-worker-sg-"
  description = "Security group for the worker server"
  vpc_id      = aws_vpc.this.id
  tags = {
    Name = "votingapp-worker-sg"
  }

  ingress {
    description     = "Allow SSH traffic from my IP"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.web_sg.id]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "data_sg" {
  name_prefix = "votingapp-data-sg-"
  description = "Security group for the data server"
  vpc_id      = aws_vpc.this.id

  tags = {
    Name = "votingapp-data-sg"
  }

  ingress {
    description     = "Allow SSH from web jump host"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.web_sg.id]
  }

  ingress {
    description = "Allow Redis from web and worker"
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"

    security_groups = [
      aws_security_group.web_sg.id,
      aws_security_group.worker_sg.id
    ]
  }

  ingress {
    description = "Allow PostgreSQL from web and worker"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"

    security_groups = [
      aws_security_group.web_sg.id,
      aws_security_group.worker_sg.id
    ]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}