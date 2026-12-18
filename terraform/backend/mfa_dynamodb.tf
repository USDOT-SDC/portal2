# ---------------------------------------------------------------------------
# DynamoDB table holding per-user TOTP enrollment state.
#
# Partition key: username
# Attributes (only the key is declared; DynamoDB is schemaless for the rest,
# so non-key attributes are documented but not defined on the table):
#   username       (S)    - partition key; the SDC/Windows username
#   totp_secret    (S)    - base32 TOTP seed
#   active         (BOOL) - true once enrollment is confirmed; verify requires it
#   fail_count     (N)    - consecutive failed TOTP attempts. The verify Lambda
#                           denies once this reaches 5 (lockout) and only ever
#                           resets it to 0 on a successful verify; an SDC
#                           operator must reset it manually to unlock. Defaults
#                           to 0 in code when absent.
#   last_used_step (N)    - the last consumed TOTP step (int from time//30).
#                           A code is accepted only if its matched step is
#                           strictly greater than this, preventing reuse/replay
#                           and a second sign-in within the same window.
#                           Defaults to -1 in code when absent.
#
# Created empty; user items are populated out-of-band (console/CLI) so the
# actual secrets are not stored in IaC.
# ---------------------------------------------------------------------------

resource "aws_dynamodb_table" "mfa_totp" {
  name         = "${var.common.environment}-mfa-totp"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "username"

  attribute {
    name = "username"
    type = "S"
  }

  tags = local.common_tags
}

# Output "mfa_totp_table" (read by the mfa repo's authorize Lambda via remote
# state, since the table now lives here) lives in outputs.tf.
