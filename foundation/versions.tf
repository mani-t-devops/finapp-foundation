terraform {
  required_version = ">= 1.11"
  required_providers {
    aws  = { source = "hashicorp/aws", version = ">= 6.59, < 7.0" }
    http = { source = "hashicorp/http", version = "~> 3.4" }
  }

  # Partial backend config: the bucket name is passed at init time, e.g.
  #   terraform init -backend-config="bucket=tfstate-<ACCOUNT_ID>-use2"
  backend "s3" {
    key          = "foundation/terraform.tfstate"
    region       = "us-east-2"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "finapp", Stack = "foundation", ManagedBy = "terraform" }
  }
}
