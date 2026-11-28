# base-infra/main.tf
terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
  # Recommended: Store base-infra state in an S3 backend so compute can read it remotely
  backend "s3" {
    key            = "base-infra/terraform.tfstate"
    region         = "ap-south-1"
  }
}

variable "aws_region" { 
    type = string
    default = "ap-south-1" 
}
variable "az"         { 
    type = string
    default = "ap-south-1a" 
}
variable "my_ip"      { 
    type = string 
    description = "Your local public IP (e.g. 203.0.113.25/32)" 
}
variable "backup_bucket_name" {
  type        = string
  description = "S3 bucket for workspace backups"
}

provider "aws" {
  region = var.aws_region
}

# 1. VPC & Public Subnet
resource "aws_vpc" "vpc" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "vllm-workspace-vpc" }
}

# 2. Multiple Public Subnets across 3 AZs for High Availability & Capacity Fallback
resource "aws_subnet" "public_subnet_a" {
  vpc_id                  = aws_vpc.vpc.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "ap-south-1a"
  map_public_ip_on_launch = true
  tags                    = { Name = "vllm-public-subnet-a" }
}

resource "aws_subnet" "public_subnet_b" {
  vpc_id                  = aws_vpc.vpc.id
  cidr_block              = "10.0.2.0/24"
  availability_zone       = "ap-south-1b"
  map_public_ip_on_launch = true
  tags                    = { Name = "vllm-public-subnet-b" }
}

resource "aws_subnet" "public_subnet_c" {
  vpc_id                  = aws_vpc.vpc.id
  cidr_block              = "10.0.3.0/24"
  availability_zone       = "ap-south-1c"
  map_public_ip_on_launch = true
  tags                    = { Name = "vllm-public-subnet-c" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.vpc.id
}

resource "aws_route_table" "public_rt" {
  vpc_id = aws_vpc.vpc.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }
}

# Associate all three subnets to the public route table
resource "aws_route_table_association" "assoc_a" {
  subnet_id      = aws_subnet.public_subnet_a.id
  route_table_id = aws_route_table.public_rt.id
}

resource "aws_route_table_association" "assoc_b" {
  subnet_id      = aws_subnet.public_subnet_b.id
  route_table_id = aws_route_table.public_rt.id
}

resource "aws_route_table_association" "assoc_c" {
  subnet_id      = aws_subnet.public_subnet_c.id
  route_table_id = aws_route_table.public_rt.id
}

# 2. Security Group Restricting SSH
resource "aws_security_group" "gpu_sg" {
  name_prefix = "vllm-gpu-"
  description = "Security group for restricted access to user IP"
  vpc_id      = aws_vpc.vpc.id

  # Allow SSH from Laptop
  ingress {
    description = "SSH from Laptop"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip]
  }

  # Allow Ollama from Laptop
  ingress {
    description = "SSH from Ollama"
    from_port   = 11434
    to_port     = 11434
    protocol    = "tcp"
    cidr_blocks = [var.my_ip]
  }

  # Allow Open WebUI from anywhere
  ingress {
    description = "WebUI from Open WebUI"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Allow vLLM from anywhere
  ingress {
    description = "vLLM Server from anywhere"
    from_port   = 8000
    to_port     = 8000
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "vllm-gpu-sg"
  }

  # Ensure old security group is not destroyed before new one is created
  lifecycle {
    create_before_destroy = true
  }
}

# 3. Persistent S3 Backup Bucket
resource "aws_s3_bucket" "backup_bucket" {
  bucket        = var.backup_bucket_name
  force_destroy = false
}

# 4. IAM Role & Profile for GPU Instance
resource "aws_iam_role" "gpu_role" {
  name = "llm-gpu-instance-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "s3_access" {
  name = "llm-s3-backup-policy"
  role = aws_iam_role.gpu_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["s3:PutObject", "s3:GetObject", "s3:ListBucket", "s3:DeleteObject"]
      Resource = [aws_s3_bucket.backup_bucket.arn, "${aws_s3_bucket.backup_bucket.arn}/*"]
    }]
  })
}

resource "aws_iam_instance_profile" "gpu_profile" {
  name = "llm-gpu-instance-profile"
  role = aws_iam_role.gpu_role.name
}

# --- OUTPUTS REQUIRED BY COMPUTE STACK ---
output "vpc_id"            { value = aws_vpc.vpc.id }
output "subnet_ids"        { value = [aws_subnet.public_subnet_a.id, aws_subnet.public_subnet_b.id, aws_subnet.public_subnet_c.id] }
output "security_group_id" { value = aws_security_group.gpu_sg.id }
output "bucket_name"       { value = aws_s3_bucket.backup_bucket.bucket }
output "iam_profile_name"  { value = aws_iam_instance_profile.gpu_profile.name }