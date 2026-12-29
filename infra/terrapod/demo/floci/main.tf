# VCS-driven demo against Floci: watched by workspace `floci-vcs`.
#
# Ordinary AWS code. Where it points comes from the workspace's environment: the "floci"
# variable set reaches every workspace labelled target=floci. On real AWS the same code
# would run unchanged on a pool whose runner ServiceAccount has an IAM role.
#
# No backend/cloud block: Terrapod manages state for VCS-driven runs.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  default_tags {
    tags = {
      env   = "floci"
      owner = "nobody"
    }
  }
}

variable "greeting" {
  type    = string
  default = "hello from a VCS-driven run"
}

resource "aws_sqs_queue" "demo" {
  name                    = "terrapod-floci-vcs-demo"
  sqs_managed_sse_enabled = true
}

resource "aws_ssm_parameter" "greeting" {
  name  = "/terrapod-floci-vcs-demo/greeting"
  type  = "SecureString"
  value = var.greeting
}

output "queue_url" {
  value = aws_sqs_queue.demo.url
}

output "parameter_arn" {
  value = aws_ssm_parameter.greeting.arn
}
