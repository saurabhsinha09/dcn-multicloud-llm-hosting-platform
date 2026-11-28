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

variable "zones" {
  type    = list(string)
  default = ["ap-south-1a", "ap-south-1b"]
}

variable "key_name" {
  type        = string
  description = "AWS SSH Key Pair Name"
}

# Standard Ollama registry models per node (leave "" to skip registry pull if using GGUF only)
variable "node_models" {
  type = list(string)
  default = [
    "qwen2.5-coder:14b",
    "deepseek-r1:14b"
  ]
}

# Pre-merged GGUF builds imported into Ollama via Modelfile on boot
variable "node_custom_ggufs" {
  type = list(object({
    alias   = string
    url     = string
    is_qwen = bool
  }))
  default = [
    {
      alias   = "qwen2.5-coder-14b-gguf"
      url     = "https://huggingface.co/bartowski/Qwen2.5-Coder-14B-Instruct-GGUF/resolve/main/Qwen2.5-Coder-14B-Instruct-Q4_K_M.gguf"
      is_qwen = true
    },
    {
      alias   = "deepseek-r1-14b-gguf"
      url     = "https://huggingface.co/bartowski/DeepSeek-R1-Distill-Qwen-14B-GGUF/resolve/main/DeepSeek-R1-Distill-Qwen-14B-Q4_K_M.gguf"
      is_qwen = false
    }
  ]
}

provider "aws" {
  region = var.aws_region
}

# 1. Base Infrastructure Remote State
data "terraform_remote_state" "base" {
  backend = "s3"
  config = {
    bucket = var.state_bucket_name
    key    = "base-infra/terraform.tfstate"
    region = var.aws_region
  }
}

locals {
  instance_count = 2
  subnet_map = {
    "ap-south-1a" = data.terraform_remote_state.base.outputs.subnet_ids[0]
    "ap-south-1b" = data.terraform_remote_state.base.outputs.subnet_ids[1]
    "ap-south-1c" = data.terraform_remote_state.base.outputs.subnet_ids[2]
  }
}

# 2. Allow Inter-Node Ollama API Traffic (Port 11434) Inside the Security Group
resource "aws_security_group_rule" "ollama_internal_ingress" {
  type              = "ingress"
  description       = "Allow Ollama API communication between GPU nodes"
  from_port         = 11434
  to_port           = 11434
  protocol          = "tcp"
  self              = true
  security_group_id = data.terraform_remote_state.base.outputs.security_group_id
}

# 3. Per-Node EBS Snapshot Lookup
data "aws_ebs_snapshot_ids" "ollama_cache_snapshots" {
  count  = local.instance_count
  owners = ["self"]

  filter {
    name   = "tag:Name"
    values = ["ollama-model-cache-snapshot-node-${count.index + 1}"]
  }

  filter {
    name   = "status"
    values = ["completed"]
  }
}

# 4. Deep Learning AMI Lookup (Ubuntu 22.04 with NVIDIA drivers)
data "aws_ami" "ubuntu_dl" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["Deep Learning OSS Nvidia Driver AMI GPU PyTorch * (Ubuntu 22.04)*"]
  }
}

# 5. Dedicated 150GB EBS Volumes (Bound to each instance's AZ)
resource "aws_ebs_volume" "model_cache" {
  count             = local.instance_count
  availability_zone = var.zones[count.index]
  size              = 150
  type              = "gp3"
  snapshot_id       = length(data.aws_ebs_snapshot_ids.ollama_cache_snapshots[count.index].ids) > 0 ? tolist(data.aws_ebs_snapshot_ids.ollama_cache_snapshots[count.index].ids)[0] : null

  tags = {
    Name = "ollama-cache-vol-${count.index + 1}"
  }
}

# 6. Multi-Zone GPU Instances (g5.xlarge = 4 vCPUs each, 8 vCPUs total)
resource "aws_instance" "gpu_vm" {
  count                       = local.instance_count
  ami                         = data.aws_ami.ubuntu_dl.id
  instance_type               = "g5.xlarge"
  subnet_id                   = local.subnet_map[var.zones[count.index]]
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
    BUCKET_NAME  = data.terraform_remote_state.base.outputs.bucket_name
    MODEL_ID     = var.node_models[count.index]
    VOLUME_ID    = replace(aws_ebs_volume.model_cache[count.index].id, "-", "")
    NODE_INDEX   = count.index
    CUSTOM_ALIAS = var.node_custom_ggufs[count.index].alias
    CUSTOM_URL   = var.node_custom_ggufs[count.index].url
    IS_QWEN_GGUF = var.node_custom_ggufs[count.index].is_qwen ? "true" : "false"
  })

  tags = {
    Name = "ollama-g5-workspace-${count.index + 1}"
    Role = count.index == 0 ? "primary-webui" : "worker-node"
  }
}

# 7. Volume Attachments
resource "aws_volume_attachment" "ebs_att" {
  count       = local.instance_count
  device_name = "/dev/xvdf"
  volume_id   = aws_ebs_volume.model_cache[count.index].id
  instance_id = aws_instance.gpu_vm[count.index].id
}

# ==============================================================================
# 8. Application Load Balancer & Target Group
# ==============================================================================

resource "aws_security_group" "alb_sg" {
  name        = "ollama-webui-alb-sg"
  description = "Allow inbound HTTP to Open-WebUI ALB"
  vpc_id      = data.terraform_remote_state.base.outputs.vpc_id

  ingress {
    description = "HTTP Public Access"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "ollama-webui-alb-sg" }
}

# Allow ALB health checks and HTTP forwarding to Open-WebUI (Port 8080) on GPU nodes
resource "aws_security_group_rule" "alb_to_webui" {
  type                     = "ingress"
  description              = "Allow ALB traffic to Open-WebUI port 8080"
  from_port                = 8080
  to_port                  = 8080
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.alb_sg.id
  security_group_id        = data.terraform_remote_state.base.outputs.security_group_id
}

resource "aws_lb" "webui_alb" {
  name               = "ollama-webui-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets = [
    data.terraform_remote_state.base.outputs.subnet_ids[0],
    data.terraform_remote_state.base.outputs.subnet_ids[1]
  ]

  tags = { Name = "ollama-webui-alb" }
}

resource "aws_lb_target_group" "webui_tg" {
  name        = "ollama-webui-tg"
  port        = 8080
  protocol    = "HTTP"
  vpc_id      = data.terraform_remote_state.base.outputs.vpc_id
  target_type = "instance"

  health_check {
    path                = "/health"
    protocol            = "HTTP"
    port                = "8080"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
    matcher             = "200"
  }
}

resource "aws_lb_target_group_attachment" "webui_attach" {
  target_group_arn = aws_lb_target_group.webui_tg.arn
  target_id        = aws_instance.gpu_vm[0].id
  port             = 8080
}

resource "aws_lb_listener" "webui_listener" {
  load_balancer_arn = aws_lb.webui_alb.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.webui_tg.arn
  }
}

# ==============================================================================
# 9. Outputs
# ==============================================================================
output "alb_dns_name" {
  description = "Public URL to access Open-WebUI via ALB"
  value       = "http://${aws_lb.webui_alb.dns_name}"
}

output "public_ips" {
  description = "Public IP addresses of both GPU nodes"
  value       = { for idx, vm in aws_instance.gpu_vm : "node_${idx + 1}" => vm.public_ip }
}

output "private_ips" {
  description = "Private IP addresses for connecting Node 2 Ollama to Open-WebUI"
  value       = { for idx, vm in aws_instance.gpu_vm : "node_${idx + 1}" => vm.private_ip }
}

output "instance_ids" {
  description = "EC2 instance IDs of both GPU nodes"
  value       = aws_instance.gpu_vm[*].id
}

output "volume_ids" {
  description = "EBS model-cache volume IDs of both GPU nodes"
  value       = aws_ebs_volume.model_cache[*].id
}

output "bucket_name" {
  description = "S3 backup bucket name from base-infra"
  value       = data.terraform_remote_state.base.outputs.bucket_name
}