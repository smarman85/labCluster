# CLI-driven demo against LocalStack: run `terraform plan` / `apply` from this directory on your
# Mac. The run itself executes on a runner Job in the cluster (workspace `localstack-cli`, agent
# mode), which gets the LocalStack endpoint from the "localstack" variable set. No GitHub needed.
#
#   export TF_CLI_CONFIG_FILE=$(git rev-parse --show-toplevel)/sensitive/terraform-plugins/terraform.rc
#   terraform init && terraform plan

terraform {
  required_version = ">= 1.6"

  cloud {
    hostname     = "terrapod.localhost:8443"
    organization = "default"
    workspaces {
      name = "localstack-cli"
    }
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {}

variable "greeting" {
  type    = string
  default = "hello from a CLI-driven run"
}

resource "aws_sqs_queue" "demo" {
  name = "terrapod-cli-demo"
}

resource "aws_ssm_parameter" "greeting" {
  name  = "/terrapod-cli-demo/greeting"
  type  = "String"
  value = var.greeting
}

output "queue_url" {
  value = aws_sqs_queue.demo.url
}

output "parameter_arn" {
  value = aws_ssm_parameter.greeting.arn
}
