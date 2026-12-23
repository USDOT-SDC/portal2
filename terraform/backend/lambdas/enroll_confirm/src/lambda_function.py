import hmac
import json
import logging
import os
import time

import boto3
import pyotp

logger = logging.getLogger()
logger.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

# boto3/botocore log full request parameters and response bodies at DEBUG --
# including the totp_secret read back from DynamoDB on every confirm. They
# inherit the root logger's level above, so pin them to WARNING regardless of
# LOG_LEVEL; this module's own logger.* calls never log the secret, only the
# AWS SDK's did.
for _noisy_logger in ("boto3", "botocore", "urllib3"):
    logging.getLogger(_noisy_logger).setLevel(logging.WARNING)

dynamodb = boto3.resource(
    "dynamodb",
    region_name=os.environ["AWS_REGION"],
)

totp_table = dynamodb.Table(os.environ["TOTP_TABLE"])

# Cap on confirm attempts before lockout. Shares the item's fail_count with the
# login Lambda; only an SDC operator (or a successful confirm) resets it.
MAX_FAILURES = 5


def verify_totp(secret_base32, code, interval=30, digits=6, valid_window=1):
    """TOTP verification via pyotp (RFC 6238). Returns the matched step (int)
    or None. Accepts +/- one window for clock drift, same as the authorize
    Lambda. Returns the step (not a bool) so the caller can seed last_used_step
    for replay prevention; pyotp.verify() only returns a bool, so each candidate
    step is checked explicitly."""
    if not code or not code.isdigit():
        return None
    totp = pyotp.TOTP(secret_base32, digits=digits, interval=interval)
    current_counter = int(time.time() // interval)
    for offset in range(-valid_window, valid_window + 1):
        step = current_counter + offset
        if hmac.compare_digest(totp.at(for_time=step * interval), code):
            return step
    return None


def _response(status_code, body):
    headers = {
        "Access-Control-Allow-Headers": "Content-Type",
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Methods": "OPTIONS,POST,GET",
        "Strict-Transport-Security": "max-age=31536000",
    }
    return {"statusCode": status_code, "headers": headers, "body": json.dumps(body)}


def confirm_enrollment(username, code):
    """Verify a code against the user's PENDING secret and, on success, promote
    the enrollment to ACTIVE. Fails closed.

    Rate limited: like the login Lambda, each attempt atomically reserves a
    slot via a conditional fail_count increment (capped at MAX_FAILURES) BEFORE
    the code is verified. This prevents brute-forcing the pending code -- which
    would otherwise both activate the enrollment and yield a code usable at
    login. The successful-confirm path resets fail_count to 0, and seeding
    last_used_step blocks replay of the confirmation code at login.

    Returns (status_code, body_dict).
    """
    try:
        item = totp_table.get_item(Key={"username": username}).get("Item")
    except Exception:
        logger.exception("DynamoDB get_item failed during enroll_confirm")
        return 500, {"message": "enrollment confirmation failed"}

    # Must be a pending enrollment (exists, has a secret, and is not yet active).
    if not item or not item.get("totp_secret") or item.get("active"):
        # Do not distinguish "no pending enrollment" from "wrong code".
        return 400, {"message": "no pending enrollment to confirm"}

    # Increment the failed count by one. The effect later is that we will check the attempt number, and reset if correct
    #   Five failed attempts locks the one-time password secret and it will have to be regenerated.
    try:
        totp_table.update_item(
            Key={"username": username},
            UpdateExpression="SET fail_count = if_not_exists(fail_count, :z) + :one",
            ConditionExpression="attribute_not_exists(fail_count) OR fail_count < :max",
            ExpressionAttributeValues={":z": 0, ":one": 1, ":max": MAX_FAILURES},
        )
    except totp_table.meta.client.exceptions.ConditionalCheckFailedException:
        return 429, {"message": "too many attempts; contact SDC to reset"}
    except Exception:
        logger.exception("DynamoDB attempt-reservation failed during enroll_confirm")
        return 500, {"message": "enrollment confirmation failed"}

    matched_step = verify_totp(item["totp_secret"], code)
    if matched_step is None:
        return 403, {"message": "incorrect one-time password"}

    # Promote to active, seeding last_used_step with the step just proven so the
    # confirmation code cannot be replayed against the login Lambda, and
    # resetting fail_count. Guard on active=false so a concurrent confirm or an
    # already-active item cannot be re-activated/clobbered.
    try:
        totp_table.update_item(
            Key={"username": username},
            UpdateExpression="SET active = :true, last_used_step = :m, fail_count = :z",
            ConditionExpression="attribute_exists(username) AND active = :false",
            ExpressionAttributeValues={":true": True, ":false": False, ":m": matched_step, ":z": 0},
        )
    except totp_table.meta.client.exceptions.ConditionalCheckFailedException:
        # Someone else confirmed concurrently, or it is no longer pending.
        return 409, {"message": "enrollment is no longer pending"}
    except Exception:
        logger.exception("DynamoDB update_item failed during enroll_confirm")
        return 500, {"message": "enrollment confirmation failed"}

    return 200, {"message": "enrollment confirmed"}


def lambda_handler(event, context):
    body_str = event.get("body")
    if not body_str:
        return _response(400, {"message": "Invalid request parameters"})

    try:
        body = json.loads(body_str)
    except (TypeError, ValueError):
        return _response(400, {"message": "Invalid request parameters"})

    username = body.get("username")
    auth_app_code = body.get("auth_app_code")
    if not username or not auth_app_code:
        return _response(400, {"message": "Invalid request parameters"})

    status_code, resp = confirm_enrollment(username, auth_app_code)
    return _response(status_code, resp)
