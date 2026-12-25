# Terraform against Floci, run from your Mac:
#
#   terraform init && terraform apply
#
# Floci keeps everything in memory. After a pod restart, `terraform apply` recreates the resources.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "endpoint" {
  type    = string
  default = "http://floci.localhost:8080"
}

# Dummy credentials and explicit endpoints, so this can never reach a real AWS account. Add an
# endpoint for each further service you use: one that's missing here would go to real AWS.
provider "aws" {
  region     = "us-east-1"
  access_key = "test"
  secret_key = "test"

  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
  s3_use_path_style           = true

  endpoints {
    dynamodb = var.endpoint
    iam      = var.endpoint
    kms      = var.endpoint
    s3       = var.endpoint
    sns      = var.endpoint
    sqs      = var.endpoint
    ssm      = var.endpoint
    sts      = var.endpoint
  }
}

resource "aws_s3_bucket" "demo" {
  bucket = "floci-demo"
}

resource "aws_sqs_queue" "demo" {
  name = "floci-demo"
}

resource "aws_dynamodb_table" "demo" {
  name         = "floci-demo"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }
}

output "queue_url" {
  value = aws_sqs_queue.demo.url
}
