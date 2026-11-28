terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
  backend "s3" {
    key    = "compute/terraform.tfstate"
    region = "ap-south-1"
  }
}

variable "aws_region" {
  type    = string
  default = "ap-south-1"
}
variable "state_bucket_name" {
  type        = string
  description = "S3 bucket containing the Terraform state"
}

variable "az" {
  type    = string
  default = "ap-south-1a"
}

variable "key_name" {
  type        = string
  description = "AWS SSH Key Pair Name"
}

provider "aws" {
  region = var.aws_region
}

# 1. Reference the Permanent Base Infrastructure State
data "terraform_remote_state" "base" {
  backend = "s3"
  config = {
    bucket = var.state_bucket_name
    key    = "base-infra/terraform.tfstate"
    region = var.aws_region
  }
}

# Map AZ string to the respective subnet ID exported from base-infra
locals {
  subnet_map = {
    "ap-south-1a" = data.terraform_remote_state.base.outputs.subnet_ids[0]
    "ap-south-1b" = data.terraform_remote_state.base.outputs.subnet_ids[1]
    "ap-south-1c" = data.terraform_remote_state.base.outputs.subnet_ids[2]
  }
}

# 2. Upload install.sh to S3 for Tier-3 fallback (Keeps user_data well under 16KB)
resource "aws_s3_object" "ollama_installer" {
  count  = fileexists("${path.module}/install.sh") ? 1 : 0
  bucket = data.terraform_remote_state.base.outputs.bucket_name
  key    = "scripts/install.sh"
  source = "${path.module}/install.sh"
  etag   = filemd5("${path.module}/install.sh")
}

# 3. Lookup Latest Completed Model Cache Snapshot
data "aws_ebs_snapshot_ids" "latest_model_cache" {
  owners = ["self"]
  filter {
    name   = "tag:Name"
    values = ["llm-model-cache-snapshot"]
  }
  filter {
    name   = "status"
    values = ["completed"]
  }
}

# 4. Ephemeral EBS Volume (Re-hydrated from snapshot if available)
resource "aws_ebs_volume" "model_cache" {
  availability_zone = var.az
  size              = 150
  type              = "gp3"
  snapshot_id       = length(data.aws_ebs_snapshot_ids.latest_model_cache.ids) > 0 ? tolist(data.aws_ebs_snapshot_ids.latest_model_cache.ids)[0] : null

  tags = {
    Name = "llm-model-cache-vol"
  }
}

# 5. Deep Learning AMI Lookup
data "aws_ami" "ubuntu_dl" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["Deep Learning OSS Nvidia Driver AMI GPU PyTorch * (Ubuntu 22.04)*"]
  }
}

# 6. GPU Instance (References Base Infra via remote state)
resource "aws_instance" "gpu_vm" {
  ami                         = data.aws_ami.ubuntu_dl.id
  instance_type               = "g5.xlarge"
  subnet_id                   = local.subnet_map[var.az]
  associate_public_ip_address = true
  vpc_security_group_ids      = [data.terraform_remote_state.base.outputs.security_group_id]
  iam_instance_profile        = data.terraform_remote_state.base.outputs.iam_profile_name
  key_name                    = var.key_name

  root_block_device {
    volume_size           = 50
    volume_type           = "gp3"
    delete_on_termination = true
  }

  # Render template directly (unencoded) - AWS provider handles base64 encoding automatically
  user_data = templatefile("${path.module}/startup.sh", {
    BUCKET_NAME = data.terraform_remote_state.base.outputs.bucket_name
  })

  depends_on = [aws_s3_object.ollama_installer]

  tags = {
    Name = "llm-gpu-workspace"
  }
}

# 7. Attach 150GB EBS Volume to Instance
resource "aws_volume_attachment" "ebs_att" {
  device_name = "/dev/xvdf"
  volume_id   = aws_ebs_volume.model_cache.id
  instance_id = aws_instance.gpu_vm.id
}

output "public_ip"   { value = aws_instance.gpu_vm.public_ip }
output "volume_id"   { value = aws_ebs_volume.model_cache.id }
output "bucket_name" { value = data.terraform_remote_state.base.outputs.bucket_name }
output "az" {
  description = "The availability zone used by the compute instance"
  value       = var.az
}