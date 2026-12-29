# CLI-driven demo against Floci: run `terraform plan` / `apply` from this directory on your
# Mac. The run itself executes on a runner Job in the cluster (workspace `floci-cli`, agent
# mode), which gets the Floci endpoint from the "floci" variable set. No GitHub needed.
#
#   export TF_CLI_CONFIG_FILE=$(git rev-parse --show-toplevel)/sensitive/terraform-plugins/terraform.rc
#   terraform init && terraform plan

terraform {
  required_version = ">= 1.6"

  cloud {
    hostname     = "terrapod.localhost:8443"
    organization = "default"
    workspaces {
      name = "floci-cli"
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
  name = "terrapod-floci-cli-demo"
}

resource "aws_ssm_parameter" "greeting" {
  name  = "/terrapod-floci-cli-demo/greeting"
  type  = "String"
  value = var.greeting
}

output "queue_url" {
  value = aws_sqs_queue.demo.url
}

output "parameter_arn" {
  value = aws_ssm_parameter.greeting.arn
}
