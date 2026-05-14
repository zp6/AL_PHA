terraform {
  required_version = ">= 1.5"

  required_providers {
    github = {
      source  = "integrations/github"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    bucket         = "alpha-terraform-state-773469078444"
    key            = "planyr-github/terraform.tfstate"
    region         = "us-west-2"
    dynamodb_table = "alpha-terraform-locks"
    encrypt        = true
  }
}

# Token is a fine-grained PAT scoped to dev-dull/AL_PHA with
# Administration:write, Contents:read, Metadata:read. Sourced from
# 1Password via infra/github/.op.env.
provider "github" {
  token = var.github_token
  owner = var.repo_owner
}
