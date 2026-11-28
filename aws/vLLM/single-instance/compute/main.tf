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

variable "model_id" {
  type        = string
  description = "Hugging Face model ID (AWQ quantized for 24GB A10G)"
  default     = "Qwen/Qwen2.5-Coder-14B-Instruct-AWQ"
}

provider "aws" {
  region = var.aws_region
}

# 1. Base Remote State
data "terraform_remote_state" "base" {
  backend = "s3"
  config = {
    bucket = var.state_bucket_name
    key    = "base-infra/terraform.tfstate"
    region = var.aws_region
  }
}

locals {
  subnet_map = {
    "ap-south-1a" = data.terraform_remote_state.base.outputs.subnet_ids[0]
    "ap-south-1b" = data.terraform_remote_state.base.outputs.subnet_ids[1]
    "ap-south-1c" = data.terraform_remote_state.base.outputs.subnet_ids[2]
  }
}

# 2. Snapshot Lookup (Optional Rehydration)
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

# 3. Dedicated 150GB EBS Volume for Hugging Face Cache & WebUI
resource "aws_ebs_volume" "model_cache" {
  availability_zone = var.az
  size              = 150
  type              = "gp3"
  snapshot_id       = length(data.aws_ebs_snapshot_ids.latest_model_cache.ids) > 0 ? tolist(data.aws_ebs_snapshot_ids.latest_model_cache.ids)[0] : null

  tags = {
    Name     = "llm-vllm-cache-vol"
    Workload = "vllm-cache"
  }
}

# 4. Deep Learning AMI Lookup
data "aws_ami" "ubuntu_dl" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["Deep Learning OSS Nvidia Driver AMI GPU PyTorch * (Ubuntu 22.04)*"]
  }
}

# 5. G5.2xlarge Instance (NVIDIA A10G 24GB)
resource "aws_instance" "gpu_vm" {
  ami                         = data.aws_ami.ubuntu_dl.id
  instance_type               = "g5.2xlarge"
  subnet_id                   = local.subnet_map[var.az]
  associate_public_ip_address = true
  vpc_security_group_ids      = [data.terraform_remote_state.base.outputs.security_group_id]
  iam_instance_profile        = data.terraform_remote_state.base.outputs.iam_profile_name
  key_name                    = var.key_name

  root_block_device {
    volume_size           = 100
    volume_type           = "gp3"
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/startup.sh", {
    BUCKET_NAME = data.terraform_remote_state.base.outputs.bucket_name
    MODEL_ID    = var.model_id
    VOLUME_ID   = replace(aws_ebs_volume.model_cache.id, "-", "") # Stripped ID for ebsnvme match
  })

  tags = {
    Name = "vllm-g5-workspace"
    Role = "vllm-host"
  }
}

# 6. Attach EBS Volume
resource "aws_volume_attachment" "ebs_att" {
  device_name = "/dev/xvdf"
  volume_id   = aws_ebs_volume.model_cache.id
  instance_id = aws_instance.gpu_vm.id
}

# 7. Outputs
output "public_ip"    { value = aws_instance.gpu_vm.public_ip }
output "volume_id"    { value = aws_ebs_volume.model_cache.id }
output "az"           { value = var.az }
output "bucket_name"  { value = data.terraform_remote_state.base.outputs.bucket_name }
output "webui_url"    { value = "http://${aws_instance.gpu_vm.public_ip}:8080" }
output "vllm_api_url" { value = "http://${aws_instance.gpu_vm.public_ip}:8000/v1" }