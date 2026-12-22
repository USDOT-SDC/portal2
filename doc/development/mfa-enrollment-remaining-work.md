# Workstation one-time password enrollment: remaining work (historical)

**Superseded.** This document described the enrollment work while the
enrollment API still lived in the **mfa** repo, behind its own separate API
Gateway. As of 2026-12-18 that API, its Lambdas, and the DynamoDB table have
moved into this repo, so the specific steps and endpoints below (the
`dev-mfa-enroll-web` API Gateway, `GET/POST /enroll`, a Cognito authorizer
local to that API, `terraform/api_enroll_web.tf`) no longer exist and should
not be followed.

For the current architecture, file responsibilities, and deploy-order
constraints, see
[Workstation one-time password: enrollment (portal2) and sign-in (mfa)](mfa-totp-enrollment.md).
