# ---------------------------------------------------------------------------
# IAM roles for the MFA enrollment Lambdas (migrated from the mfa repo's
# terraform/iam.tf). mfa's authorize Lambda shared one role across authorize,
# enroll_begin and enroll_confirm; since authorize stays in the mfa repo while
# the other two move here, that role is split: the mfa repo keeps its own
# role for authorize, and these are new, equivalent roles for the Lambdas that
# now live here, scoped to only what they actually use (logs, and either
# DynamoDB access to the TOTP table or permission to invoke the enrollment
# Lambdas).
# ---------------------------------------------------------------------------

resource "aws_iam_role" "mfa_enroll_lambda_role" {
  name = "${var.common.app_slug}-mfa-enroll-lambda-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
  tags = local.common_tags
}

resource "aws_iam_role_policy" "mfa_enroll_lambda" {
  name = "mfa_enroll_lambda"
  role = aws_iam_role.mfa_enroll_lambda_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:us-east-1:*:*:*"
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:UpdateItem", "dynamodb:PutItem"]
        Resource = aws_dynamodb_table.mfa_totp.arn
      }
    ]
  })
}

# enroll_web does not touch DynamoDB directly; it invokes enroll_begin and
# enroll_confirm (above) and relays their responses.
resource "aws_iam_role" "mfa_enroll_web_role" {
  name = "${var.common.app_slug}-mfa-enroll-web-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
  tags = local.common_tags
}

resource "aws_iam_role_policy" "mfa_enroll_web" {
  name = "mfa_enroll_web"
  role = aws_iam_role.mfa_enroll_web_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:us-east-1:*:*:*"
      },
      {
        Effect = "Allow"
        Action = "lambda:InvokeFunction"
        Resource = [
          aws_lambda_function.enroll_begin.arn,
          aws_lambda_function.enroll_confirm.arn,
        ]
      }
    ]
  })
}
