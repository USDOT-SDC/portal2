import base64
import hashlib
import hmac
import importlib.util
import json
import os
import struct
import sys
import time
import types
import unittest
from unittest.mock import MagicMock

# --- shared test harness: stub boto3, inject mock tables -------------------
os.environ.setdefault("AWS_REGION", "us-east-1")
os.environ.setdefault("TOTP_TABLE", "test-mfa-totp")

SRC = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


class _ConditionalCheckFailedException(Exception):
    pass


def _load(module_name, path, table_mock):
    """Load a lambda module with boto3 stubbed to return table_mock."""
    fake_boto3 = types.ModuleType("boto3")
    fake_resource = MagicMock(name="dynamodb_resource")
    fake_resource.Table.return_value = table_mock
    fake_boto3.resource = MagicMock(return_value=fake_resource)
    sys.modules["boto3"] = fake_boto3
    spec = importlib.util.spec_from_file_location(module_name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    mod.totp_table = table_mock
    return mod


def totp_code(secret, step):
    key = base64.b32decode(secret + "=" * ((8 - len(secret) % 8) % 8))
    digest = hmac.new(key, struct.pack(">Q", step), hashlib.sha1).digest()
    o = digest[-1] & 0x0F
    v = struct.unpack(">I", digest[o:o + 4])[0] & 0x7FFFFFFF
    return str(v % 10 ** 6).zfill(6)


def current_step():
    return int(time.time() // 30)


# ---------------------------------------------------------------------------
class TestEnrollBegin(unittest.TestCase):
    def setUp(self):
        self.table = MagicMock(name="totp_table")
        self.table.meta.client.exceptions.ConditionalCheckFailedException = \
            _ConditionalCheckFailedException
        self.mod = _load("enroll_begin",
                         os.path.join(SRC, "enroll_begin", "src", "lambda_function.py"),
                         self.table)

    def _event(self, **body):
        return {"body": json.dumps(body)}

    def test_generated_secret_is_valid_base32(self):
        s = self.mod.generate_secret_base32()
        # decodable as base32 (with padding restored) and 160-bit
        raw = base64.b32decode(s + "=" * ((8 - len(s) % 8) % 8))
        self.assertEqual(len(raw), 20)

    def test_otpauth_uri_contains_secret_and_issuer(self):
        uri = self.mod.otpauth_uri("alice", "JBSWY3DPEHPK3PXP")
        self.assertTrue(uri.startswith("otpauth://totp/"))
        self.assertIn("secret=JBSWY3DPEHPK3PXP", uri)
        self.assertIn("issuer=", uri)

    def test_begin_creates_pending_item(self):
        res = self.mod.lambda_handler(self._event(username="alice"), None)
        self.assertEqual(res["statusCode"], 200)
        body = json.loads(res["body"])
        self.assertIn("otpauth_uri", body)
        # PutItem called with active=False (pending) and a condition.
        kwargs = self.table.put_item.call_args.kwargs
        self.assertFalse(kwargs["Item"]["active"])
        self.assertIn("ConditionExpression", kwargs)

    def test_begin_refused_when_active_exists(self):
        self.table.put_item.side_effect = _ConditionalCheckFailedException()
        res = self.mod.lambda_handler(self._event(username="alice"), None)
        self.assertEqual(res["statusCode"], 409)

    def test_missing_username_400(self):
        res = self.mod.lambda_handler(self._event(), None)
        self.assertEqual(res["statusCode"], 400)

    def test_missing_body_400(self):
        res = self.mod.lambda_handler({}, None)
        self.assertEqual(res["statusCode"], 400)

    # --- QR BMP output -----------------------------------------------------

    def _decode_bmp_header(self, bmp):
        # BITMAPFILEHEADER (14) + BITMAPINFOHEADER (40)
        magic = bmp[:2]
        file_size, _, _, offset = struct.unpack("<IHHI", bmp[2:14])
        (info_size, width, height, planes, bits, compression,
         size_image, _, _, _, _) = struct.unpack("<IiiHHIIiiII", bmp[14:54])
        return {
            "magic": magic, "file_size": file_size, "offset": offset,
            "info_size": info_size, "width": width, "height": height,
            "planes": planes, "bits": bits, "compression": compression,
            "size_image": size_image,
        }

    def test_response_includes_qr_bmp(self):
        res = self.mod.lambda_handler(self._event(username="alice"), None)
        body = json.loads(res["body"])
        self.assertIn("qr_bmp_base64", body)
        bmp = base64.b64decode(body["qr_bmp_base64"])
        self.assertEqual(bmp[:2], b"BM")

    def test_bmp_header_is_valid_24bit(self):
        bmp = self.mod.qr_bmp_bytes("otpauth://totp/x?secret=ABCDEF")
        h = self._decode_bmp_header(bmp)
        self.assertEqual(h["magic"], b"BM")
        self.assertEqual(h["info_size"], 40)
        self.assertEqual(h["planes"], 1)
        self.assertEqual(h["bits"], 24)
        self.assertEqual(h["compression"], 0)  # BI_RGB (uncompressed)
        # square image
        self.assertEqual(h["width"], h["height"])
        self.assertGreater(h["width"], 0)
        # declared file size matches actual length
        self.assertEqual(h["file_size"], len(bmp))
        self.assertEqual(h["offset"], 54)

    def test_bmp_dimensions_match_matrix_and_scale(self):
        import segno
        data = "otpauth://totp/x?secret=ABCDEF"
        border = self.mod.QR_BORDER
        scale = self.mod.QR_SCALE
        # expected module count across one side, including the quiet-zone border
        modules = sum(1 for _ in segno.make(data, error="m").matrix_iter(scale=1, border=border))
        expected_px = modules * scale
        h = self._decode_bmp_header(self.mod.qr_bmp_bytes(data, scale=scale, border=border))
        self.assertEqual(h["width"], expected_px)
        self.assertEqual(h["height"], expected_px)

    def test_bmp_pixel_data_length_with_padding(self):
        # Row bytes padded to a 4-byte boundary; total pixel bytes must match.
        bmp = self.mod.qr_bmp_bytes("otpauth://totp/x?secret=ABCDEF")
        h = self._decode_bmp_header(bmp)
        row = h["width"] * 3
        row_padded = row + ((-row) % 4)
        self.assertEqual(h["size_image"], row_padded * h["height"])
        self.assertEqual(len(bmp) - h["offset"], h["size_image"])


# ---------------------------------------------------------------------------
class TestEnrollConfirm(unittest.TestCase):
    SECRET = "JBSWY3DPEHPK3PXP"

    def setUp(self):
        self.table = MagicMock(name="totp_table")
        self.table.meta.client.exceptions.ConditionalCheckFailedException = \
            _ConditionalCheckFailedException
        self.mod = _load("enroll_confirm",
                         os.path.join(SRC, "enroll_confirm", "src", "lambda_function.py"),
                         self.table)
        self.step = current_step()
        self.code = totp_code(self.SECRET, self.step)

    def _event(self, **body):
        return {"body": json.dumps(body)}

    def _pending(self):
        self.table.get_item.return_value = {"Item": {
            "username": "alice", "totp_secret": self.SECRET, "active": False}}

    def test_confirm_activates_on_valid_code(self):
        self._pending()
        res = self.mod.lambda_handler(
            self._event(username="alice", auth_app_code=self.code), None)
        self.assertEqual(res["statusCode"], 200)
        # Two writes: the attempt reservation, then the activation.
        self.assertEqual(self.table.update_item.call_count, 2)
        kwargs = self.table.update_item.call_args.kwargs  # last = activation
        self.assertTrue(kwargs["ExpressionAttributeValues"][":true"])
        self.assertIn("active = :false", kwargs["ConditionExpression"])
        # seeds last_used_step so the confirm code can't be replayed at login
        self.assertEqual(kwargs["ExpressionAttributeValues"][":m"], self.step)

    def test_confirm_wrong_code_403(self):
        self._pending()
        res = self.mod.lambda_handler(
            self._event(username="alice", auth_app_code="000000"), None)
        self.assertEqual(res["statusCode"], 403)
        # The reservation increment runs; activation does not.
        self.assertEqual(self.table.update_item.call_count, 1)
        self.assertIn("fail_count < :max",
                      self.table.update_item.call_args.kwargs["ConditionExpression"])

    def test_rate_limited_after_max_attempts(self):
        # Reservation increment hits the cap -> 429, no verification.
        self._pending()
        self.table.update_item.side_effect = _ConditionalCheckFailedException()
        res = self.mod.lambda_handler(
            self._event(username="alice", auth_app_code=self.code), None)
        self.assertEqual(res["statusCode"], 429)
        # Only the reservation was attempted.
        self.assertEqual(self.table.update_item.call_count, 1)

    def test_no_pending_enrollment_400(self):
        self.table.get_item.return_value = {}
        res = self.mod.lambda_handler(
            self._event(username="ghost", auth_app_code=self.code), None)
        self.assertEqual(res["statusCode"], 400)
        self.table.update_item.assert_not_called()

    def test_already_active_not_reconfirmable(self):
        self.table.get_item.return_value = {"Item": {
            "username": "alice", "totp_secret": self.SECRET, "active": True}}
        res = self.mod.lambda_handler(
            self._event(username="alice", auth_app_code=self.code), None)
        self.assertEqual(res["statusCode"], 400)
        self.table.update_item.assert_not_called()

    def test_concurrent_confirm_conflict_409(self):
        # Reservation succeeds; the activation write loses to a concurrent
        # confirm -> 409. Only the activation (active=:false condition) raises.
        self._pending()

        def side_effect(**kwargs):
            if "active = :false" in kwargs.get("ConditionExpression", ""):
                raise _ConditionalCheckFailedException()
            return {}

        self.table.update_item.side_effect = side_effect
        res = self.mod.lambda_handler(
            self._event(username="alice", auth_app_code=self.code), None)
        self.assertEqual(res["statusCode"], 409)
        self.assertEqual(self.table.update_item.call_count, 2)

    def test_missing_params_400(self):
        res = self.mod.lambda_handler(self._event(username="alice"), None)
        self.assertEqual(res["statusCode"], 400)


if __name__ == "__main__":
    unittest.main()
