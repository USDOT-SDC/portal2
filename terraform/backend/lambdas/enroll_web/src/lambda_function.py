"""Web-based TOTP enrollment.

JSON API (resources "/mfa/enroll/begin" and "/mfa/enroll/confirm")
--------------------------------------------------------------------
Called by the SDC portal (browser JavaScript) with
"Authorization: <Cognito ID token>". Both routes are POST:

  POST /mfa/enroll/begin    -> starts enrollment; returns {secret, qr_png_base64}.
  POST /mfa/enroll/confirm  -> body {"otp": "123456"}; confirms enrollment.

Authentication is NOT done here. API Gateway's built-in Cognito User Pools
authorizer validates the ID token (signature, expiry, issuer, audience) before
this Lambda is invoked and rejects anything else with 401. The validated claims
arrive in event["requestContext"]["authorizer"]["claims"]; the username is taken
only from there, never from the request body, so a caller can only enroll
themselves. The Lambda fails closed if the claims are missing, which would mean
the authorizer was removed from the route.
"""

import json
import logging
import os

import boto3

logger = logging.getLogger()
logger.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

# boto3/botocore log full request parameters and response bodies at DEBUG --
# including the secret/QR PNG in enroll_begin's invoke response, relayed
# through this Lambda's own lambda:Invoke call below. They inherit the root
# logger's level above, so pin them to WARNING regardless of LOG_LEVEL; this
# module's own logger.* calls never log the secret, only the AWS SDK's did.
for _noisy_logger in ("boto3", "botocore", "urllib3"):
    logging.getLogger(_noisy_logger).setLevel(logging.WARNING)

# Names of the existing enrollment Lambdas to invoke (kept unchanged).
FN_ENROLL_BEGIN = os.environ.get("FN_ENROLL_BEGIN", "dev-mfa-enroll-begin")
FN_ENROLL_CONFIRM = os.environ.get("FN_ENROLL_CONFIRM", "dev-mfa-enroll-confirm")

# Browser origin allowed to read JSON API responses (the portal). API Gateway
# also sets this header on its own 4xx/5xx responses; see api_enroll_web.tf.
ALLOWED_ORIGIN = os.environ.get("ALLOWED_ORIGIN", "")

# API Gateway resource paths for the JSON API (see ../../mfa_api.tf).
API_BEGIN_RESOURCE = "/mfa/enroll/begin"
API_CONFIRM_RESOURCE = "/mfa/enroll/confirm"

lambda_client = boto3.client("lambda", region_name=os.environ["AWS_REGION"])

# --- Cognito username -> AD username mapping --------------------------------
# AD usernames are not logically guaranteed to equal Cognito usernames. They do
# match today, so this dictionary is empty and the function returns the Cognito
# username unchanged. If a mismatch is ever found, add an entry here; if it
# becomes widespread, move this lookup to DynamoDB.
_USERNAME_MAP = {}

def get_ad_username(cognito_username):
    return _USERNAME_MAP.get(cognito_username, cognito_username)


# --- Invoke the existing enrollment Lambdas (unchanged) ---------------------
def _invoke(function_name, body):
    event = {"body": json.dumps(body)}
    resp = lambda_client.invoke(
        FunctionName=function_name,
        InvocationType="RequestResponse",
        Payload=json.dumps(event).encode("utf-8"),
    )
    payload = json.loads(resp["Payload"].read())
    status = payload.get("statusCode", 500)
    try:
        inner = json.loads(payload.get("body", "{}"))
    except (TypeError, ValueError):
        inner = {}
    return status, inner


# --- JSON API (Cognito authorizer at the gateway) ---------------------------
def _json_response(status_code, payload):
    headers = {
        "Content-Type": "application/json",
        "Strict-Transport-Security": "max-age=31536000",
        # The begin response contains the TOTP secret; never cache it.
        "Cache-Control": "no-store",
    }
    if ALLOWED_ORIGIN:
        headers["Access-Control-Allow-Origin"] = ALLOWED_ORIGIN
    return {"statusCode": status_code, "headers": headers, "body": json.dumps(payload)}


def _json_error(status_code, message):
    return _json_response(status_code, {"message": message})


def _username_from_authorizer(event):
    """Return the Cognito username from the claims API Gateway validated, or
    None if they are absent or are not from an ID token."""
    claims = ((event.get("requestContext") or {}).get("authorizer") or {}).get("claims") or {}
    if claims.get("token_use") != "id":
        return None
    return claims.get("cognito:username") or None


def api_begin(username):
    status, inner = _invoke(FN_ENROLL_BEGIN, {"username": username})
    if status == 409:
        return _json_error(409, "You already have an active one-time password. Contact SDC to reset it.")
    if status != 200:
        return _json_error(502, "Could not start enrollment. Please try again later.")
    return _json_response(200, {
        "secret": inner.get("secret", ""),
        "qr_png_base64": inner.get("qr_png_base64", ""),
    })


def api_confirm(username, event):
    try:
        otp = str(json.loads(event.get("body") or "{}").get("otp", "")).strip()
    except (TypeError, ValueError, AttributeError):
        otp = ""
    if not otp:
        return _json_error(400, "Missing one-time password.")

    status, inner = _invoke(FN_ENROLL_CONFIRM, {"username": username, "auth_app_code": otp})
    if status == 200:
        return _json_response(200, {"message": "Your one-time password is now active."})
    if status == 429:
        return _json_error(429, "Too many attempts. Contact SDC to reset your enrollment.")
    if status == 403:
        return _json_error(403, "Incorrect one-time password. Please try again.")
    return _json_error(400, inner.get("message", "Enrollment could not be confirmed."))


def handle_json_api(event, resource):
    cognito_username = _username_from_authorizer(event)
    if not cognito_username:
        # Only reachable if the Cognito authorizer is missing from the route.
        logger.error("request reached %s without validated Cognito ID-token claims", resource)
        return _json_error(401, "Not authenticated.")
    username = get_ad_username(cognito_username)

    method = (event.get("httpMethod") or "").upper()
    if method != "POST":
        return _json_error(405, "Method not allowed.")
    if resource == API_BEGIN_RESOURCE:
        return api_begin(username)
    return api_confirm(username, event)


def lambda_handler(event, context):
    resource = event.get("resource") or ""
    return handle_json_api(event, resource)
