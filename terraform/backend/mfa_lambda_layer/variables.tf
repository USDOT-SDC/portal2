variable "module_name" {}
variable "module_slug" {}
variable "common" {}
locals {
  tags = {
    module = "mfa_lambda_layer"
  }
}
