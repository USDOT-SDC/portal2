# Workstation one-time password: enrollment (portal2) and sign-in (mfa)

This describes the current state of workstation multi-factor authentication
and what changed to get here. It covers this repo's side: the DynamoDB table
and the Lambdas/API routes/frontend that let a user **provision** a TOTP
secret. The Lambda that **checks** a TOTP code at workstation sign-in, and
the Windows credential provider that calls it, live in the **mfa** repo; see
[mfa/doc/development/totp-authentication.md](../../../mfa/doc/development/totp-authentication.md).

> A security review of this transition found open issues on both sides; see
> [mfa-totp-security-findings.md](mfa-totp-security-findings.md).

## What changed

Workstation sign-in moved from login.gov-based verification to a TOTP (RFC
6238) code checked against a secret in DynamoDB. A user gets that secret by
scanning a QR code (or typing a manual key) into an authenticator app from a
new "Workstation One-Time Password" section on the portal dashboard.

Originally, enrollment was built as a separate API Gateway + set of Lambdas
inside the **mfa** repo, with the portal only providing the dashboard page.
As of 2026-12-18, the DynamoDB table and all three enrollment Lambdas
(`enroll_begin`, `enroll_confirm`, `enroll_web`) moved into this repo, onto
this backend's own API Gateway. The mfa repo now owns only the `authorize`
Lambda that workstation sign-in calls; see that repo's doc for why the split
landed there. The only remaining cross-repo coupling is one-way: mfa reads
this repo's DynamoDB table ARN via Terraform remote state.

## DynamoDB

| File | Responsibility |
|---|---|
| `terraform/backend/mfa_dynamodb.tf` | `aws_dynamodb_table.mfa_totp` (`<env>-mfa-totp`), partition key `username`. Non-key attributes (`totp_secret`, `active`, `fail_count`, `last_used_step`) are documented in the file's comments but not declared — DynamoDB is schemaless, and the table is created empty; items are populated by the enrollment flow below, never by Terraform. |
| `terraform/backend/outputs.tf` | Outputs `mfa_totp_table` (`{name, arn}`), surfaced at the root in `terraform/outputs.tf` under `backend.mfa_totp_table` so the mfa repo can read it via remote state. |

## Enrollment Lambdas

Three Lambdas, invoked in a chain: the portal calls `enroll_web`, which
invokes `enroll_begin` or `enroll_confirm` and relays the result. Only
`enroll_begin`/`enroll_confirm` touch DynamoDB directly.

| Lambda | Source | What it does |
|---|---|---|
| `enroll_begin` | `terraform/backend/lambdas/enroll_begin/src/lambda_function.py` | Generates a random base32 TOTP secret, writes a *pending* (`active = false`) item, and returns the `otpauth://` URI, the raw secret, and a QR PNG. Refuses (409) if an *active* enrollment already exists — only an SDC operator can clear that; a never-confirmed pending enrollment can be retried/overwritten. |
| `enroll_confirm` | `terraform/backend/lambdas/enroll_confirm/src/lambda_function.py` | Verifies a submitted code against the pending secret (`pyotp`, ±1 window) and, on success, flips the item to `active = true`. Rate-limited: each attempt atomically reserves a slot via a conditional `fail_count` increment before verifying, capped at 5. Seeds `last_used_step` on success so the confirmation code can't be replayed at sign-in. |
| `enroll_web` | `terraform/backend/lambdas/enroll_web/src/lambda_function.py` | The only one reachable from the internet. Takes the Cognito ID-token claims API Gateway already validated (never trusts a username in the request body), maps Cognito username → AD username (currently the identity function; see `_USERNAME_MAP` in the source if that ever needs to differ), and invokes `enroll_begin`/`enroll_confirm` by Lambda name. Sets `Access-Control-Allow-Origin` on its own responses (API Gateway's CORS handling only covers the `OPTIONS` preflight, not the real POST response from a proxy integration). |
| `terraform/backend/lambdas/tests/test_enroll.py` | Unit tests for `enroll_begin`/`enroll_confirm` with DynamoDB mocked. **Known pre-existing bug, not introduced by the migration:** it asserts a `qr_bmp_base64`/`qr_bmp_bytes` BMP-format QR response, but the Lambda returns PNG (`qr_png_base64`/`qr_png_bytes`) — those specific assertions fail. |

Supporting Terraform:

| File | Responsibility |
|---|---|
| `terraform/backend/mfa_provision_lambda.tf` | Defines the three `aws_lambda_function` resources above (Python 3.14). `enroll_begin`/`enroll_confirm` get the shared layer below; `enroll_web` needs no layer (stdlib + boto3 only). |
| `terraform/backend/mfa_lambda_layer/` | Lambda layer providing `segno` (QR generation) and `pyotp` (TOTP) to `enroll_begin`/`enroll_confirm`, built the same way as `../lambda_cognito_layer` (pip installs into `src/python/lib/<runtime>/site-packages` at plan time; requires pip on `PATH`). |
| `terraform/backend/mfa_iam.tf` | `aws_iam_role.mfa_enroll_lambda_role` (logs + DynamoDB `GetItem`/`UpdateItem`/`PutItem` on the TOTP table) for `enroll_begin`/`enroll_confirm`; `aws_iam_role.mfa_enroll_web_role` (logs + `lambda:InvokeFunction` on those two) for `enroll_web`. |

## API routes

| File | Responsibility |
|---|---|
| `terraform/backend/mfa_api.tf` | Adds `/mfa`, `/mfa/enroll`, `/mfa/enroll/begin`, `/mfa/enroll/confirm` to this backend's existing API Gateway (`aws_api_gateway_rest_api.portal`). `POST` on `begin`/`confirm` uses the same Cognito authorizer (`aws_api_gateway_authorizer.portal`) as the rest of the portal API and proxies to `enroll_web`; `OPTIONS` on both is a CORS-preflight mock integration (no auth — browsers send no token on preflight). |
| `terraform/backend/api.tf` | `local.other_deployment_hash_map.mfa_enroll` — part of the hash that forces a new API Gateway deployment when anything about these routes changes (resource-built REST APIs don't redeploy automatically on `terraform apply`; see the comment above `aws_api_gateway_deployment.portal`). |

There is deliberately no longer a separate API Gateway for enrollment (the
old `mfa/terraform/api_enroll_web.tf`, now deleted) — these routes live
alongside every other portal API route, behind the same authorizer.

## Frontend

| File | Responsibility |
|---|---|
| `terraform/frontend/interface/src/app/pages/dashboard/user-mfa/mfa-enrollment.component.ts` / `.html` | The "Workstation One-Time Password" dashboard section: a button to begin enrollment, the QR code/secret once begun, and a code box to confirm. |
| `terraform/frontend/interface/src/app/services/api.service.ts` | `mfa_enroll_begin()`, `mfa_enroll_confirm(otp)`, and the `mfa_enroll_enabled` flag (true whenever `environment.resource_urls.mfa_enroll_api` is non-empty). Sends the same `Authorization: Bearer <ID token>` header used for the rest of the portal's API calls. |
| `terraform/frontend/interface/src/app/app.module.ts` | Registers the component. |
| `terraform/frontend/interface/src/app/pages/dashboard/dashboard.component.html` | Mounts `<app-mfa-enrollment>` below My Workstations. |
| `terraform/frontend/interface/src/environments/environment.ts`, `environment.dev.ts`, `environment.prod.ts` | **Checked-in** files actually used by `ng build` (see "things to know" below); `resource_urls.mfa_enroll_api` points at `portal-api.<fqdn>/v1/mfa/enroll`. |
| `terraform/frontend/environment.ts.tpl`, `terraform/frontend/interface_build.tf`, `terraform/frontend/variables.tf`, `terraform/modules.tf` | Terraform's own copy of the same value (`mfa_enroll_api_url`), now computed directly from this backend's own `resource_urls.portal_api` instead of a separate repo's remote state. See "things to know" — this generated file is *not* what the build actually uses. |

### Things to know

- **The generated environment file is not used by the build.** Terraform
  writes `terraform/frontend/environment.<env>.ts` from `environment.ts.tpl`,
  but `ng build` uses the checked-in files in `src/environments/`. Changing
  `modules.tf`/`environment.ts.tpl` does not change what users see — the
  checked-in files are what matter.
- **The portal must send the ID token, not the access token.** `enroll_web`
  rejects claims whose `token_use` isn't `id`. `ApiService.auth_header`
  already sends the ID token.
- **Error messages come from the Lambda.** The page shows whatever `message`
  field the API returns (e.g. "Incorrect one-time password", "Too many
  attempts", "an active enrollment already exists"). No client-side error
  mapping beyond a fallback message.
- **Deploy-order constraint:** Lambda function names (`<env>-mfa-enroll-*`)
  and the DynamoDB table name (`<env>-mfa-totp`) are unchanged from when the
  mfa repo owned them, so they collide if both repos' Terraform try to own
  them at once. **Apply the mfa repo first** (it destroys its copies), **then
  this repo** (which creates them fresh) — see that repo's plans/deployment
  notes for the `-target` sequencing needed to break the chicken-and-egg
  remote-state read.
