# ---------------------------------------------------------------------------
# JSON API for browser-based TOTP enrollment, served by the enroll_web
# Lambda. Nested under /mfa/enroll on the portal's own API Gateway, behind
# the same Cognito authorizer as the rest of the portal API. Migrated from
# the mfa repo's dedicated "<env>-mfa-enroll-web" API Gateway (now deleted),
# which exposed the same two routes at /enroll/begin and /enroll/confirm.
#
#   POST /mfa/enroll/begin    : Authorization: <ID token>; returns secret + QR.
#   POST /mfa/enroll/confirm  : Authorization: <ID token>; body {"otp": "..."}.
#   OPTIONS on both           : CORS preflight (no auth; browsers send no token).
# ---------------------------------------------------------------------------

locals {
  mfa_enroll_routes = toset(["begin", "confirm"])
  mfa_enroll_cors_response_headers = {
    "method.response.header.Access-Control-Allow-Credentials" = true
    "method.response.header.Access-Control-Allow-Headers"     = true
    "method.response.header.Access-Control-Allow-Methods"     = true
    "method.response.header.Access-Control-Allow-Origin"      = true
    "method.response.header.Access-Control-Expose-Headers"    = true
    "method.response.header.Access-Control-Max-Age"           = true
  }
  mfa_enroll_cors_response_values = {
    "method.response.header.Access-Control-Allow-Credentials" = "'true'"
    "method.response.header.Access-Control-Allow-Headers"     = "'Content-Type,X-Amz-Date,Authorization,X-Api-Key,X-Amz-Security-Token'"
    "method.response.header.Access-Control-Allow-Methods"     = "'POST,OPTIONS'"
    "method.response.header.Access-Control-Allow-Origin"      = "'*'"
    "method.response.header.Access-Control-Expose-Headers"    = "'Content-Type,X-Amz-Date,Authorization,X-Api-Key,X-Amz-Security-Token,Access-Control-Allow-Origin'"
    "method.response.header.Access-Control-Max-Age"           = "'600'"
  }
}

resource "aws_api_gateway_resource" "mfa" {
  rest_api_id = aws_api_gateway_rest_api.portal.id
  parent_id   = aws_api_gateway_rest_api.portal.root_resource_id
  path_part   = "mfa"
}

resource "aws_api_gateway_resource" "mfa_enroll" {
  rest_api_id = aws_api_gateway_rest_api.portal.id
  parent_id   = aws_api_gateway_resource.mfa.id
  path_part   = "enroll"
}

resource "aws_api_gateway_resource" "mfa_enroll_route" {
  for_each    = local.mfa_enroll_routes
  rest_api_id = aws_api_gateway_rest_api.portal.id
  parent_id   = aws_api_gateway_resource.mfa_enroll.id
  path_part   = each.key
}

# === POST (Cognito authorizer, same as the rest of the portal API) ===
resource "aws_api_gateway_method" "mfa_enroll_post" {
  for_each      = local.mfa_enroll_routes
  rest_api_id   = aws_api_gateway_rest_api.portal.id
  resource_id   = aws_api_gateway_resource.mfa_enroll_route[each.key].id
  http_method   = "POST"
  authorization = "COGNITO_USER_POOLS"
  authorizer_id = aws_api_gateway_authorizer.portal.id
}

resource "aws_api_gateway_integration" "mfa_enroll_post" {
  for_each                = local.mfa_enroll_routes
  rest_api_id             = aws_api_gateway_rest_api.portal.id
  resource_id             = aws_api_gateway_resource.mfa_enroll_route[each.key].id
  http_method             = aws_api_gateway_method.mfa_enroll_post[each.key].http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.enroll_web.invoke_arn
}

resource "aws_api_gateway_method_response" "mfa_enroll_post" {
  for_each    = local.mfa_enroll_routes
  rest_api_id = aws_api_gateway_rest_api.portal.id
  resource_id = aws_api_gateway_resource.mfa_enroll_route[each.key].id
  http_method = aws_api_gateway_method.mfa_enroll_post[each.key].http_method
  status_code = "200"
  response_models = {
    "application/json" = "Empty"
  }
}

# === OPTIONS (CORS preflight, no auth: browsers send no token) ===
resource "aws_api_gateway_method" "mfa_enroll_options" {
  for_each      = local.mfa_enroll_routes
  rest_api_id   = aws_api_gateway_rest_api.portal.id
  resource_id   = aws_api_gateway_resource.mfa_enroll_route[each.key].id
  http_method   = "OPTIONS"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "mfa_enroll_options" {
  for_each    = local.mfa_enroll_routes
  rest_api_id = aws_api_gateway_rest_api.portal.id
  resource_id = aws_api_gateway_resource.mfa_enroll_route[each.key].id
  http_method = aws_api_gateway_method.mfa_enroll_options[each.key].http_method
  type        = "MOCK"
  request_templates = {
    "application/json" = "{\"statusCode\": 200}"
  }
  depends_on = [aws_api_gateway_method.mfa_enroll_options]
}

resource "aws_api_gateway_method_response" "mfa_enroll_options" {
  for_each            = local.mfa_enroll_routes
  rest_api_id         = aws_api_gateway_rest_api.portal.id
  resource_id         = aws_api_gateway_resource.mfa_enroll_route[each.key].id
  http_method         = aws_api_gateway_method.mfa_enroll_options[each.key].http_method
  status_code         = "200"
  response_parameters = local.mfa_enroll_cors_response_headers
  response_models = {
    "application/json" = "Empty"
  }
  depends_on = [aws_api_gateway_method.mfa_enroll_options]
}

resource "aws_api_gateway_integration_response" "mfa_enroll_options" {
  for_each            = local.mfa_enroll_routes
  rest_api_id         = aws_api_gateway_rest_api.portal.id
  resource_id         = aws_api_gateway_resource.mfa_enroll_route[each.key].id
  http_method         = aws_api_gateway_method.mfa_enroll_options[each.key].http_method
  status_code         = aws_api_gateway_method_response.mfa_enroll_options[each.key].status_code
  response_parameters = local.mfa_enroll_cors_response_values
  depends_on          = [aws_api_gateway_method_response.mfa_enroll_options]
}

# === Allow the portal's API Gateway to invoke enroll_web ===
resource "aws_lambda_permission" "mfa_enroll_web_apigw" {
  statement_id  = "AllowAPIInvokeMfaEnrollWeb"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.enroll_web.function_name
  principal     = "apigateway.amazonaws.com"
  # Covers both routes (begin, confirm) and both methods (POST, OPTIONS) under
  # any stage, matching the pattern api_resource/lambda.tf uses per-route.
  source_arn = "${aws_api_gateway_rest_api.portal.execution_arn}/*/*/mfa/enroll/*"
}
