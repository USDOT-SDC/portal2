# ---------------------------------------------------------------------------
# Lambda layer
#
# Dependency install (venv + pip) is done by scripts\1.5-venv.bat, which
# populates:
#   terraform/build/layer/python/lib/python3.11/site-packages
# Terraform's archive_file then zips that tree into the layer artifact.
# Run scripts\1.5-venv.bat before plan/apply whenever requirements.txt changes.
# ---------------------------------------------------------------------------

data "archive_file" "mfa_login_gov_layer" {
  type        = "zip"
  # source_dir must be the parent of python/ so the archive contains the
  # required "python/..." prefix. Lambda adds python/ to the runtime path;
  # without that prefix the layer's packages are not importable.
  source_dir  = "${path.module}/build/layer"
  output_path = "${path.module}/mfa-login-gov-layer.zip"
}

# Supporting layer
resource "aws_lambda_layer_version" "mfa_login_gov_layer" {
  filename         = data.archive_file.mfa_login_gov_layer.output_path
  layer_name       = "${local.env}-mfa-login-gov-layer"
  source_code_hash = data.archive_file.mfa_login_gov_layer.output_base64sha256

  compatible_architectures = [
    "arm64",
    "x86_64"
  ]
  compatible_runtimes = [
    "python3.11",
  ]

  description = "Libraries to support Windows MFA-Login.gov integration"
}


# Package the authorize function source (src/lambdas/authorize/*.py) as the
# function code. Excludes __pycache__ so stale bytecode isn't shipped.
data "archive_file" "api_lambda_authorize" {
  type        = "zip"
  source_dir  = "${path.module}/../src/lambdas/authorize"
  output_path = "${path.module}/lambda-authorize.zip"
  excludes    = ["__pycache__"]
}

# Authorize with Login.gov
resource "aws_lambda_function" "api_lambda_authorize" {
  function_name = "${local.env}-mfa-login-gov-authorize"
  filename = data.archive_file.api_lambda_authorize.output_path
  source_code_hash = data.archive_file.api_lambda_authorize.output_base64sha256
  runtime       = "python3.11"
  handler       = "lambda_function.lambda_handler"
  timeout       = 29
  role          = aws_iam_role.api_lambda_role.arn

  # Environment Variables
  environment {
    variables = {
      #LOG_LEVEL      = "INFO"
      LOG_LEVEL      = "DEBUG"

      TOTP_TABLE = aws_dynamodb_table.mfa_totp.name

      CLIENT_ID = var.client_id
      REDIRECT_URI = var.redirect_uri
      BASE_URL = var.base_url
    }
  }

  #vpc_config {
  #    security_group_ids = [
  #        var.api_lambda_security_group,
  #    ]
  #    subnet_ids         = [
  #        var.api_lambda_subnet_1a,
  #        var.api_lambda_subnet_1b,
  #    ]
      #vpc_id             = var.api_lambda_vpc
  #}

  layers = [
    aws_lambda_layer_version.mfa_login_gov_layer.arn
  ]

  # Tags
  tags = merge(
    #var.api_lambda_tags,
    var.global_tags
  )
}

# Provisioning a direct invocation URL for the Lambda function
# Uncomment if decided to go this route
#resource "aws_lambda_function_url" "api_lambda_authorize_url" {
#  function_name = aws_lambda_function.api_lambda_authorize.function_name
#  authorization_type = "AWS_IAM"  # Adjust as necessary for your security requirements
#
#  cors {
#    allow_credentials = false
#    allow_headers     = ["*"]
#    allow_methods     = ["GET", "POST", "PUT", "DELETE", "PATCH", "HEAD"] 
#    allow_origins     = ["*"]  # Adjust this to restrict allowed origins
#    expose_headers    = []
#    max_age           = 0
#  }
#}



# ---------------------------------------------------------------------------
# Enrollment Lambdas (scaffold). Same shared role, layer, and TOTP table as the
# authorize function. Names deliberately omit "login-gov".
# ---------------------------------------------------------------------------

# Enrollment: begin (generate pending TOTP secret)
data "archive_file" "enroll_begin" {
  type        = "zip"
  source_dir  = "${path.module}/../src/lambdas/enroll_begin"
  output_path = "${path.module}/lambda-enroll-begin.zip"
  excludes    = ["__pycache__"]
}

resource "aws_lambda_function" "enroll_begin" {
  function_name    = "${local.env}-mfa-enroll-begin"
  filename         = data.archive_file.enroll_begin.output_path
  source_code_hash = data.archive_file.enroll_begin.output_base64sha256
  runtime          = "python3.11"
  handler          = "lambda_function.lambda_handler"
  timeout          = 29
  role             = aws_iam_role.api_lambda_role.arn

  environment {
    variables = {
      LOG_LEVEL  = "DEBUG"
      TOTP_TABLE = aws_dynamodb_table.mfa_totp.name
    }
  }

  layers = [
    aws_lambda_layer_version.mfa_login_gov_layer.arn
  ]

  tags = merge(
    var.global_tags
  )
}

# Enrollment: confirm (verify code against pending secret, activate)
data "archive_file" "enroll_confirm" {
  type        = "zip"
  source_dir  = "${path.module}/../src/lambdas/enroll_confirm"
  output_path = "${path.module}/lambda-enroll-confirm.zip"
  excludes    = ["__pycache__"]
}

resource "aws_lambda_function" "enroll_confirm" {
  function_name    = "${local.env}-mfa-enroll-confirm"
  filename         = data.archive_file.enroll_confirm.output_path
  source_code_hash = data.archive_file.enroll_confirm.output_base64sha256
  runtime          = "python3.11"
  handler          = "lambda_function.lambda_handler"
  timeout          = 29
  role             = aws_iam_role.api_lambda_role.arn

  environment {
    variables = {
      LOG_LEVEL  = "DEBUG"
      TOTP_TABLE = aws_dynamodb_table.mfa_totp.name
    }
  }

  layers = [
    aws_lambda_layer_version.mfa_login_gov_layer.arn
  ]

  tags = merge(
    var.global_tags
  )
}


# ---------------------------------------------------------------------------
# Web enrollment (enroll_web): serves the JSON API for the portal
# (/enroll/begin, /enroll/confirm, Cognito authorizer at the gateway). Publicly
# reachable via its own regional API Gateway (see api_enroll_web.tf). It does
# NOT touch DynamoDB directly; it invokes the
# enroll_begin / enroll_confirm Lambdas (which are unchanged).
# ---------------------------------------------------------------------------



data "archive_file" "enroll_web" {
  type        = "zip"
  source_dir  = "${path.module}/../src/lambdas/enroll_web"
  output_path = "${path.module}/lambda-enroll-web.zip"
  excludes    = ["__pycache__"]
}

resource "aws_lambda_function" "enroll_web" {
  function_name    = "${local.env}-mfa-enroll-web"
  filename         = data.archive_file.enroll_web.output_path
  source_code_hash = data.archive_file.enroll_web.output_base64sha256
  runtime          = "python3.11"
  handler          = "lambda_function.lambda_handler"
  timeout          = 29
  role             = aws_iam_role.enroll_web_role.arn

  environment {
    variables = {
      LOG_LEVEL         = "DEBUG"
      ALLOWED_ORIGIN    = var.portal_origin
      FN_ENROLL_BEGIN   = aws_lambda_function.enroll_begin.function_name
      FN_ENROLL_CONFIRM = aws_lambda_function.enroll_confirm.function_name
    }
  }

  layers = [
    aws_lambda_layer_version.mfa_login_gov_layer.arn
  ]

  tags = merge(var.global_tags)
}
