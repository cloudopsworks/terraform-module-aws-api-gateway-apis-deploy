##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#       WebSite: https://cloudops.works
#     Distributed Under Apache v2.0 License
#

language {
  compatible_with {
    opentofu = ">= 1.12"
  }
}

terraform {
  # Complete with required providers for the module
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.35"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.8"
    }
    deepmerge = {
      source  = "isometry/deepmerge"
      version = "~> 1.3"
    }
  }
}
