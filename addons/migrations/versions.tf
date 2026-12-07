terraform {
  required_version = ">= 1.2.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0.0"
    }
    null = {
      source  = "hashicorp/null"
      version = ">= 2.1.0"
    }
  }
}
