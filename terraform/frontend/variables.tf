variable "module_name" {}
variable "module_slug" {}
variable "common" {}
variable "backend" {}
variable "fqdn" {}

# Base URL (host/path, no scheme) of the MFA repo's web enrollment API. Empty
# hides the portal's one-time password enrollment section.
variable "mfa_enroll_api_url" {
  type    = string
  default = ""
}
locals {
  common_tags = {
    "Module Slug" = var.module_slug
  }
}
