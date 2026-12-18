# use caution when making changes to outputs
# outputs are in the tfstate and may be used by other configurations
output "mfa_lambda_layer" {
  value = aws_lambda_layer_version.mfa_lambda_layer
}
