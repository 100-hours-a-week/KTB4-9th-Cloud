provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = "cosmos"
      Version   = "v3-wade"
      Component = "loadtest"
      ManagedBy = "Terraform"
    }
  }
}
