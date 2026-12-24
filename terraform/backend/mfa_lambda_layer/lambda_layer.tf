# ---------------------------------------------------------------------------
# Lambda layer: TOTP/QR dependencies (segno, pyotp) for the MFA enrollment
# Lambdas (enroll_begin, enroll_confirm). boto3 is not listed; it ships with
# the Lambda runtime already.
#
# Follows the same build-at-plan-time approach as ../lambda_cognito_layer:
# pip installs straight into src/python/lib/<runtime>/site-packages, which
# Terraform then zips and uploads. Requires pip on PATH at plan/apply time.
# ---------------------------------------------------------------------------

locals {
  layer_name      = "mfa_lambda_layer"
  description     = "TOTP/QR dependencies (segno, pyotp) for the MFA enrollment lambdas"
  runtime_name    = "python"
  runtime_version = "3.14"
  runtime         = "${local.runtime_name}${local.runtime_version}"
  src_path        = "backend\\mfa_lambda_layer\\src"
  packages_path   = "${local.src_path}\\python\\lib\\${local.runtime}\\site-packages"
  last_rotation   = var.common.time.rotating.days.30
  mark_path       = "${local.packages_path}\\.mark"
}

resource "terraform_data" "pip_install" {
  triggers_replace = {
    # Change whitespace in requirements.txt or delete site packages dir to trigger one time
    requirements = filesha256("${path.module}/requirements.txt")
    # If site packages does not exist, ensures it's built before trying to zip non-existent path
    mark_file_exists = fileexists(local.mark_path)
    # Ensures site packages are rebuilt and upgraded often
    last_rotation = local.last_rotation
  }

  provisioner "local-exec" {
    command = "if exist ${local.src_path}\\python\\ rmdir ${local.src_path}\\python /S /Q"
  }

  provisioner "local-exec" {
    command = "if not exist ${local.packages_path} mkdir ${local.packages_path} & echo ${timestamp()} > ${local.mark_path}"
  }

  provisioner "local-exec" {
    command = "pip install --platform manylinux2014_x86_64 --only-binary=:all: --no-binary=:none: --implementation cp --python-version ${local.runtime_version} --upgrade -t ${local.packages_path} -r ${path.module}\\requirements.txt"
  }
}

data "archive_file" "deployment_package" {
  type        = "zip"
  source_dir  = local.src_path
  output_path = "${path.module}/deployment/package.zip"
  # Glob patterns, matched by the archive provider (>= 2.5.0) while it zips.
  # Do not wrap these in fileset(): pip_install rewrites src/ during apply, so
  # fileset() would return a different list than it did at plan time and fail
  # with "function returned an inconsistent result".
  excludes = [
    ".venv/**/*",
    "**/__pycache__/**/*",
    "**/*.dist-info/**/*",
    "**/.mark",
  ]
  depends_on = [terraform_data.pip_install]
}

resource "aws_s3_object" "deployment_package" {
  bucket      = var.common.terraform_bucket.bucket
  key         = "portal/deployment_packages/mfa_lambda_layer.zip"
  source      = data.archive_file.deployment_package.output_path
  source_hash = data.archive_file.deployment_package.output_base64sha256
  depends_on  = [data.archive_file.deployment_package]
  override_provider {
    default_tags {
      tags = {}
    }
  }
}

resource "aws_lambda_layer_version" "mfa_lambda_layer" {
  layer_name               = local.layer_name
  description              = local.description
  s3_bucket                = aws_s3_object.deployment_package.bucket
  s3_key                   = aws_s3_object.deployment_package.key
  s3_object_version        = aws_s3_object.deployment_package.version_id
  compatible_runtimes      = [local.runtime]
  compatible_architectures = ["x86_64"]
}
