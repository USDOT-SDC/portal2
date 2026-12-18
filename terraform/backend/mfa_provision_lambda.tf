# ---------------------------------------------------------------------------
# MFA enrollment Lambdas, migrated from the mfa repo. Only the authorize
# Lambda (answers "is this user's one-time password correct?") stays in the
# mfa repo; everything that helps a user provision their TOTP secret lives
# here, alongside the DynamoDB table it reads/writes (mfa_dynamodb.tf). The
# only remaining cross-repo dependency is the table's ARN, which the mfa
# repo's authorize Lambda reads via remote state (see outputs.tf).
# ---------------------------------------------------------------------------

# Enrollment: begin (generate pending TOTP secret)
data "archive_file" "enroll_begin" {
  type        = "zip"
  source_dir  = "${path.module}/lambdas/enroll_begin/src"
  output_path = "${path.module}/lambdas/enroll_begin/lambda_deployment_package.zip"
  excludes    = ["__pycache__"]
}

resource "aws_lambda_function" "enroll_begin" {
  function_name    = "${var.common.environment}-mfa-enroll-begin"
  filename         = data.archive_file.enroll_begin.output_path
  source_code_hash = data.archive_file.enroll_begin.output_base64sha256
  runtime          = "python3.14"
  handler          = "lambda_function.lambda_handler"
  timeout          = 29
  role             = aws_iam_role.mfa_enroll_lambda_role.arn

  environment {
    variables = {
      LOG_LEVEL  = "DEBUG"
      TOTP_TABLE = aws_dynamodb_table.mfa_totp.name
    }
  }

  layers = [
    module.mfa_lambda_layer.mfa_lambda_layer.arn
  ]

  tags = local.common_tags
}

# Enrollment: confirm (verify code against pending secret, activate)
data "archive_file" "enroll_confirm" {
  type        = "zip"
  source_dir  = "${path.module}/lambdas/enroll_confirm/src"
  output_path = "${path.module}/lambdas/enroll_confirm/lambda_deployment_package.zip"
  excludes    = ["__pycache__"]
}

resource "aws_lambda_function" "enroll_confirm" {
  function_name    = "${var.common.environment}-mfa-enroll-confirm"
  filename         = data.archive_file.enroll_confirm.output_path
  source_code_hash = data.archive_file.enroll_confirm.output_base64sha256
  runtime          = "python3.14"
  handler          = "lambda_function.lambda_handler"
  timeout          = 29
  role             = aws_iam_role.mfa_enroll_lambda_role.arn

  environment {
    variables = {
      LOG_LEVEL  = "DEBUG"
      TOTP_TABLE = aws_dynamodb_table.mfa_totp.name
    }
  }

  layers = [
    module.mfa_lambda_layer.mfa_lambda_layer.arn
  ]

  tags = local.common_tags
}


# ---------------------------------------------------------------------------
# Web enrollment (enroll_web): serves the JSON API the portal calls
# (/mfa/enroll/begin, /mfa/enroll/confirm on the portal's own API Gateway, see
# mfa_api.tf), behind the portal's existing Cognito authorizer. It does NOT
# touch DynamoDB directly; it invokes enroll_begin / enroll_confirm above.
# Only boto3 (stdlib to the runtime) is needed, so it takes no layer.
# ---------------------------------------------------------------------------

data "archive_file" "enroll_web" {
  type        = "zip"
  source_dir  = "${path.module}/lambdas/enroll_web/src"
  output_path = "${path.module}/lambdas/enroll_web/lambda_deployment_package.zip"
  excludes    = ["__pycache__"]
}

resource "aws_lambda_function" "enroll_web" {
  function_name    = "${var.common.environment}-mfa-enroll-web"
  filename         = data.archive_file.enroll_web.output_path
  source_code_hash = data.archive_file.enroll_web.output_base64sha256
  runtime          = "python3.14"
  handler          = "lambda_function.lambda_handler"
  timeout          = 29
  role             = aws_iam_role.mfa_enroll_web_role.arn

  environment {
    variables = {
      LOG_LEVEL         = "DEBUG"
      ALLOWED_ORIGIN    = "https://${aws_route53_record.portal.name}"
      FN_ENROLL_BEGIN   = aws_lambda_function.enroll_begin.function_name
      FN_ENROLL_CONFIRM = aws_lambda_function.enroll_confirm.function_name
    }
  }

  tags = local.common_tags
}
