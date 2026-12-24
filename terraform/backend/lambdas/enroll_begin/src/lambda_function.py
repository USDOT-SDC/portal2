import base64
import io
import json
import logging
import os
import secrets as _secrets
import urllib.parse

import boto3
import segno

logger = logging.getLogger()
logger.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

# boto3/botocore log full request parameters and response bodies at DEBUG --
# including the totp_secret this Lambda just wrote. They inherit the root
# logger's level above, so pin them to WARNING regardless of LOG_LEVEL; this
# module's own logger.* calls never log the secret, only the AWS SDK's did.
for _noisy_logger in ("boto3", "botocore", "urllib3"):
    logging.getLogger(_noisy_logger).setLevel(logging.WARNING)

dynamodb = boto3.resource(
    "dynamodb",
    region_name=os.environ["AWS_REGION"],
)

totp_table = dynamodb.Table(os.environ["TOTP_TABLE"])

# Issuer label shown in the authenticator app.
ISSUER = os.environ.get("TOTP_ISSUER", "SDC Workstation")

# 160-bit (20-byte) secret, the RFC 4226 recommended size and the de-facto
# standard for Google Authenticator / Authy compatibility.
SECRET_BYTES = 20

# QR rendering: each QR module is QR_SCALE x QR_SCALE pixels, with a quiet-zone
# border of QR_BORDER modules. Chosen so the result is comfortably scannable by
# a phone camera on the small logon tile.
QR_SCALE = 6
QR_BORDER = 4


def generate_secret_base32():
    """Generate a cryptographically random base32 TOTP seed (no padding)."""
    raw = _secrets.token_bytes(SECRET_BYTES)
    return base64.b32encode(raw).decode("ascii").rstrip("=")


def otpauth_uri(username, secret_base32):
    """Build the otpauth:// provisioning URI for QR/manual entry."""
    label = urllib.parse.quote(f"{ISSUER}:{username}")
    params = urllib.parse.urlencode({
        "secret": secret_base32,
        "issuer": ISSUER,
        "algorithm": "SHA1",
        "digits": 6,
        "period": 30,
    })
    return f"otpauth://totp/{label}?{params}"


def qr_png_bytes(data, scale=QR_SCALE, border=QR_BORDER):
    """Build a PNG image of the QR code encoding `data`. Used by the web
    enrollment page, where browsers render PNG in a data: URI."""
    buf = io.BytesIO()
    segno.make(data, error="m").save(buf, kind="png", scale=scale, border=border)
    return buf.getvalue()


def _response(status_code, body):
    headers = {
        "Access-Control-Allow-Headers": "Content-Type",
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Methods": "OPTIONS,POST,GET",
        "Strict-Transport-Security": "max-age=31536000",
    }
    return {"statusCode": status_code, "headers": headers, "body": json.dumps(body)}


def begin_enrollment(username):
    """Create a PENDING TOTP enrollment for the user and return the otpauth URI
    plus a ready-to-display QR PNG.

    Overwrite protection: refuse if an ACTIVE enrollment already exists. Only
    an SDC operator (or a future explicit reset flow) may clear an active
    secret, so a PutItem here cannot silently replace a working enrollment and
    lock the user out. A prior PENDING (never-confirmed) enrollment IS allowed
    to be replaced, so an abandoned/mistyped begin can be retried.

    Returns (status_code, body_dict).
    """
    secret = generate_secret_base32()
    item = {
        "username": username,
        "totp_secret": secret,
        "active": False,       # PENDING until confirmed
        "fail_count": 0,
        "last_used_step": -1,
    }
    try:
        totp_table.put_item(
            Item=item,
            # Allow create when no item exists, or overwrite only a non-active
            # (pending) item. Never overwrite an active enrollment.
            ConditionExpression=(
                "attribute_not_exists(username) OR active = :false"
            ),
            ExpressionAttributeValues={":false": False},
        )
    except totp_table.meta.client.exceptions.ConditionalCheckFailedException:
        # An active enrollment already exists.
        return 409, {"message": "an active enrollment already exists; contact SDC to reset"}
    except Exception:
        logger.exception("DynamoDB put_item failed during enroll_begin")
        return 500, {"message": "enrollment failed"}

    uri = otpauth_uri(username, secret)
    qr_png = base64.b64encode(qr_png_bytes(uri)).decode("ascii")
    return 200, {
        "message": "enrollment started; scan the QR code, then confirm with a one-time password",
        "otpauth_uri": uri,
        "secret": secret,
        "qr_png_base64": qr_png,
    }


def lambda_handler(event, context):
    body_str = event.get("body")
    if not body_str:
        return _response(400, {"message": "Invalid request parameters"})

    try:
        body = json.loads(body_str)
    except (TypeError, ValueError):
        return _response(400, {"message": "Invalid request parameters"})

    username = body.get("username")
    if not username:
        return _response(400, {"message": "Invalid request parameters"})

    status_code, resp = begin_enrollment(username)
    return _response(status_code, resp)
