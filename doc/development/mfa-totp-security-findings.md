# MFA/TOTP transition: security findings (portal2 side)

**Status as of 2026-12-23:** the Critical and High findings below have been
fixed; the Low finding (CORS preflight) is an accepted risk. These were found during a
security review of the login.gov→TOTP transition described in
[mfa-totp-enrollment.md](mfa-totp-enrollment.md). Findings whose root cause is
in the mfa repo (not portal2) are tracked in
[mfa/doc/development/totp-security-findings.md](../../../mfa/doc/development/totp-security-findings.md)
instead; this document covers only portal2-side findings.

## Critical

### Any authenticated portal user can read or overwrite any user's TOTP secret

**Status: fixed (module removed).** The `ddb_crud` module had no known caller
in either repo, so it was deleted: the endpoint, its Lambda and its IAM role.
The fix takes effect once portal2 is applied. The broader `portal_lambdas`
role still has `dynamodb:*` on all resources, so an explicit `Deny` on the
TOTP table there remains worthwhile hardening. The description below is of
the code before removal.

**Where:** `terraform/backend/ddb_crud/src/lambda_function.py:18-19`, `terraform/backend/ddb_crud/iam.tf:60,64`

`ddb_crud` is a generic DynamoDB CRUD endpoint, unrelated to MFA, that takes
`table_name` directly from the request's query string:

```python
table_name = event["queryStringParameters"]["table_name"]
table = boto3.resource("dynamodb").Table(table_name)
```

Its Lambda role is granted `dynamodb:*` on `Resource: "*"` (`iam.tf:60,64`),
with no table allowlist. Since the `mfa_totp` DynamoDB table (defined in
`terraform/backend/mfa_dynamodb.tf`) lives in the same AWS account as every
other portal table, any caller with a valid Cognito ID token can:

- **Read any user's secret:**
  `GET /v1/ddb_crud?table_name=<env>-mfa-totp&hash_key=username&username=<victim>`
  returns the victim's `totp_secret` in the response body.
- **Overwrite any user's secret / clear a lockout:**
  `POST /v1/ddb_crud?table_name=<env>-mfa-totp` with body
  `{"username":"<victim>","totp_secret":"<attacker-controlled>","active":true,"fail_count":0}`
  replaces the victim's enrollment with one the attacker knows, and resets
  any lockout at the same time.

Reaching this only requires a valid Cognito token. The pre-sign-up Lambda
(`terraform/backend/cognito/pre_sign_up_lambda/lambda_function.py`)
auto-confirms any `DOT-PIV` federated sign-in even when no matching portal
user exists, so anyone with a DOT PIV card can obtain one.

**Impact:** full compromise of the TOTP second factor for any user —
read, plant, or lock out at will.

**Suggested fix:** restrict `ddb_crud` to an explicit allowlist of table
names it's meant to serve (it predates the MFA table and was never meant to
cover it), or add an explicit `Deny` on the `mfa_totp` table's ARN to its
IAM policy and to the broader `portal_lambdas` role
(`terraform/backend/iam.tf`), which also carries `dynamodb:*`/`Resource: "*"`.

## High

### TOTP secrets are written to CloudWatch Logs at the configured log level

**Status: fixed.**

**Where:** `terraform/backend/mfa_provision_lambda.tf:29,60,99` (`LOG_LEVEL = "DEBUG"` for `enroll_begin`, `enroll_confirm`, `enroll_web`); `terraform/backend/lambdas/enroll_begin/src/lambda_function.py:12-13`; `terraform/backend/lambdas/enroll_confirm/src/lambda_function.py:10-11`; `terraform/backend/lambdas/enroll_web/src/lambda_function.py:26-27`

All three Lambdas called `logging.getLogger().setLevel(os.environ.get("LOG_LEVEL", "INFO"))`
— i.e. they set the **root** logger's level, which botocore inherits. At
`DEBUG`, botocore logs full request parameters and response bodies for every
AWS API call it makes (confirmed in `botocore/endpoint.py` and
`botocore/parsers.py`). Terraform sets `LOG_LEVEL=DEBUG` for all three, so:

- `enroll_begin` logged the brand-new `totp_secret` (via the `PutItem` call)
  every time a user started enrollment.
- `enroll_confirm` logged the secret (via the `GetItem` response) every time a
  user confirmed.
- `enroll_web` logged the secret too, independently of the other two: it
  calls `lambda_client.invoke(FN_ENROLL_BEGIN, ...)` and relays the response,
  which contains `secret`/`qr_png_base64` — botocore logs that `lambda:Invoke`
  response body at DEBUG the same way it logs DynamoDB responses. This path
  was missed in the first pass of this fix and found by asking "did this
  cover every Lambda, not just the two touching DynamoDB directly?".

Anyone with read access to these Lambdas' CloudWatch Log groups could have
harvested every enrolled secret. This is the portal2-side half of the
finding; the mfa-side half (the `authorize` Lambda logging the secret on
every workstation sign-in) is tracked in the mfa repo's findings doc.

**Fix applied:** all three Lambdas now explicitly pin the `boto3`,
`botocore`, and `urllib3` loggers to `WARNING` on module load, regardless of
`LOG_LEVEL`. `LOG_LEVEL` itself was left at `DEBUG`; none of these Lambdas'
own `logger.*` calls printed the secret directly, only the AWS SDK's own
logging did. No log purge or forced re-enrollment was done — this is still
in development with no real users enrolled.

## Low

### Enrollment CORS preflight allows any origin, with credentials

**Where:** `terraform/backend/mfa_api.tf` (`mfa_enroll_cors_response_values`, `Access-Control-Allow-Origin = "'*'"` / `Access-Control-Allow-Credentials = "'true'"`)

The `OPTIONS` preflight on `/mfa/enroll/begin` and `/mfa/enroll/confirm`
answers with a wildcard origin and `Allow-Credentials: true`, looser than the
old mfa-repo API (which echoed the configured `portal_origin`). This isn't
currently exploitable — the actual `POST` goes through a bearer token, not
cookies, and `enroll_web`'s real response (not the preflight) only sets
`Access-Control-Allow-Origin` to the portal's own origin
(`terraform/backend/lambdas/enroll_web/src/lambda_function.py`, `ALLOWED_ORIGIN`).
Still worth tightening for defense in depth and consistency with the rest of
the API.

**Suggested fix:** pin the preflight's `Access-Control-Allow-Origin` to the
portal's own origin (`https://portal.<fqdn>`) instead of `'*'`, matching
`ALLOWED_ORIGIN` in `mfa_provision_lambda.tf`.

## Checked, not a finding

- **Who can enroll:** `enroll_web` takes the username only from the
  Cognito-validated ID-token claims, never from the request body, so a caller
  can only start/confirm enrollment for themselves (independent of the
  `ddb_crud` issue above, which bypasses this entirely by going straight to
  the table).
- **Lockout/replay under concurrency:** the conditional DynamoDB writes in
  `enroll_confirm` hold up against concurrent attempts.
- **Frontend:** `mfa-enrollment.component.ts`/`.html` render the secret and QR
  code without introducing their own vulnerability.
