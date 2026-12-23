# Backend
module "be" {
  module_name  = "Backend"
  module_slug  = "be"
  source       = "./backend"
  common       = local.common
  route53_zone = data.terraform_remote_state.infrastructure.outputs.route53_zone
  certificates = data.terraform_remote_state.infrastructure.outputs.certificates
  fqdn         = var.fqdn
}

# Frontend
module "fe" {
  module_name = "Frontend"
  module_slug = "fe"
  source      = "./frontend"
  common      = local.common
  fqdn        = var.fqdn
  backend = {
    resource_urls = module.be.resource_urls
    s3 = {
      portal = module.be.s3.portal
    }
    cognito = module.be.cognito
  }
  # Host and path only (no scheme), matching the other resource_urls. The
  # enrollment routes live on this portal's own API Gateway (see
  # backend/mfa_api.tf), not a separate one in the mfa repo.
  mfa_enroll_api_url = "${module.be.resource_urls.portal_api}/mfa/enroll"
}
