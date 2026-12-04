# Workstation one-time password enrollment: remaining work

This document lists what is left before the portal's "Workstation One-Time
Password" section works for users, in dev and in prod.

## Background

Users enroll the one-time password (TOTP) they need to sign in to SDC
workstations. The enrollment API lives in the **mfa** repository; the portal
only provides the page.

- **API (mfa repo):** the `dev-mfa-enroll-web` API Gateway. It has two new
  routes, `POST /enroll/begin` and `POST /enroll/confirm`. API Gateway's
  built-in Cognito authorizer checks the user's ID token on both, so the
  enrollment Lambda does no authentication itself. The older HTML flow at
  `/enroll` is unchanged.
- **Portal (this repo):** a dashboard section, below My Workstations, that
  calls those routes with the same `Authorization: Bearer <id_token>` header
  the portal sends to its own API.

## What has been done in portal2

| File | Change |
|---|---|
| `terraform/frontend/interface/src/app/pages/dashboard/user-mfa/mfa-enrollment.component.ts` and `.html` | New dashboard section: a button, the QR code and secret, and a code box |
| `terraform/frontend/interface/src/app/services/api.service.ts` | `mfa_enroll_begin()`, `mfa_enroll_confirm(otp)`, and `mfa_enroll_enabled` |
| `terraform/frontend/interface/src/app/app.module.ts` | Registers the new component |
| `terraform/frontend/interface/src/app/pages/dashboard/dashboard.component.html` | Places `<app-mfa-enrollment>` below My Workstations |
| `terraform/frontend/interface/src/environments/environment.ts`, `environment.dev.ts` | `mfa_enroll_api` set to the dev API |
| `terraform/frontend/interface/src/environments/environment.prod.ts` | `mfa_enroll_api` left empty (section hidden in prod) |
| `terraform/data.tf`, `terraform/modules.tf`, `terraform/frontend/variables.tf`, `terraform/frontend/interface_build.tf`, `terraform/frontend/environment.ts.tpl` | Read the MFA API URL from the mfa repo's Terraform state into the generated environment file |

The section is hidden whenever `mfa_enroll_api` is empty.

## Remaining work for dev

### 1. Apply the mfa repo

As of 2026-12-04, the dev API (`jeq688wnpf`) still has only `GET,POST /enroll`,
no Cognito authorizer, and a stage last deployed on 2026-11-12. The new routes
do not exist yet. Until they do, the portal section appears but its button
fails.

In `mfa/terraform`, run plan and apply for dev. The plan should:

- add the authorizer `dev-mfa-enroll-api-cognito`;
- add the resources `/enroll/begin` and `/enroll/confirm`, each with `POST` and
  `OPTIONS`;
- add the CORS gateway responses and a new deployment;
- update the `dev-mfa-enroll-web` Lambda.

It should **not** destroy the existing `/enroll` resource or its `GET`/`POST`
methods.

### 2. Build the portal, then plan and apply it

`terraform/frontend/interface_build.tf` uploads whatever is in
`terraform/frontend/interface_build/` at plan time, so the build must come
before the plan:

```
2-frontend-init dev
3-tfplan dev
4-tfapply dev
```

`2-frontend-init dev` runs `ng build --configuration development`, which uses
the checked-in `src/environments/environment.dev.ts`. That file already
contains the dev API URL, so no environment change is needed for dev.

The portal's CloudFront distribution uses the CachingDisabled policy, so no
cache invalidation is needed; a browser refresh is enough.

### 3. Verify

1. **CORS preflight** should return `200` with an `Access-Control-Allow-Origin`
   header:

   ```
   curl -i -X OPTIONS -H "Origin: https://portal.sdc-dev.dot.gov" -H "Access-Control-Request-Method: POST" https://jeq688wnpf.execute-api.us-east-1.amazonaws.com/dev/enroll/begin
   ```

2. **A request without a token** should be rejected by the gateway with `401`:

   ```
   curl -i -X POST https://jeq688wnpf.execute-api.us-east-1.amazonaws.com/dev/enroll/begin
   ```

3. **In the portal**, sign in and open the dashboard. "Workstation One-Time
   Password" should appear below My Workstations. Clicking the button starts a
   real enrollment for your user. If you already have an active one-time
   password, the page shows a message saying so instead.

## Remaining work for prod

1. **Set the portal origin in the mfa repo.** In
   `mfa/terraform/env_vars/prod.tfvars`, set `portal_origin` to the prod
   portal's origin (for example `https://portal.sdc.dot.gov`). The default is
   the dev portal; without this, the browser blocks the API's responses.
2. **Apply the mfa repo to prod.** Note the `enroll_api_url` output.
3. **Set the URL in the portal.** In
   `terraform/frontend/interface/src/environments/environment.prod.ts`, set
   `mfa_enroll_api` to that URL **without** `https://`, matching the other
   entries in `resource_urls`.
4. **Build, plan and apply portal2 for prod**, in that order:

   ```
   2-frontend-init prod
   3-tfplan prod
   4-tfapply prod
   ```

5. **Verify** with the same three checks as dev, using the prod URLs.

## Things to know

- **The generated environment file is not used by the build.** Terraform writes
  `terraform/frontend/environment.<env>.ts` from `environment.ts.tpl`, but
  `ng build` uses the checked-in files in `src/environments/`. So the
  `data.tf`/`modules.tf` wiring does not change what users see. The
  checked-in files are what matter, which is why prod step 3 is a manual edit.
- **The portal must send the ID token, not the access token.** The Lambda
  rejects tokens whose `token_use` is not `id`. `ApiService.auth_header`
  already sends the ID token.
- **Local development is blocked by CORS.** The API only allows the deployed
  portal's origin, so `ng serve` on `localhost:4200` cannot call it. Testing
  locally would need `portal_origin` to allow more than one origin; this has
  not been done.
- **Error messages come from the API.** The page shows the `message` field the
  Lambda returns (for example "Incorrect one-time password", "Too many
  attempts", "already have an active one-time password"). It has no error
  handling of its own beyond a fallback message.
- **The page is unstyled.** The button and input are plain HTML and look
  different from the rest of the dashboard. Adding `class="btn btn-primary"` to
  the buttons in `mfa-enrollment.component.html` would match the existing
  style.
- **The older HTML enrollment flow is kept.** It remains at `GET /enroll` and
  `POST /enroll` on the same API. Once the portal section is in use, it can be
  removed from the mfa repo (`terraform/api_enroll_web.tf` and the HTML code in
  `src/lambdas/enroll_web/lambda_function.py`).
