data "aws_caller_identity" "current" {}

data "aws_ssm_parameter" "account_id" {
  name = "account_id"
}

data "aws_ssm_parameter" "region" {
  name = "region"
}

data "aws_ssm_parameter" "environment" {
  name = "environment"
}

data "aws_ssm_parameter" "support_email" {
  name = "support_email"
}

data "aws_ssm_parameter" "admin_email" {
  name = "admin_email"
}

data "terraform_remote_state" "infrastructure" {
  backend = "s3"
  config = {
    region = "us-east-1"
    bucket = "${nonsensitive(data.aws_ssm_parameter.environment.value)}.sdc.dot.gov.platform.terraform"
    key    = "infrastructure/terraform/terraform.tfstate"
  }
}

data "terraform_remote_state" "research_teams" {
  backend = "s3"
  config = {
    region = "us-east-1"
    bucket = "${nonsensitive(data.aws_ssm_parameter.environment.value)}.sdc.dot.gov.platform.terraform"
    key    = "research-teams/terraform/terraform.tfstate"
  }
}

data "git_commit" "head" {
  directory = path.root
  revision  = "@"
}


# MFA repository state. It exposes the base URL of the Cognito-authorized web
# enrollment API (POST <url>/begin, POST <url>/confirm). The MFA configuration
# also reads this configuration's state (for the Cognito user pool), so the
# default below lets portal2 plan and apply before MFA has been deployed; the
# portal hides the enrollment section while the URL is empty.
data "terraform_remote_state" "mfa" {
  backend = "s3"
  config = {
    region = "us-east-1"
    bucket = "${nonsensitive(data.aws_ssm_parameter.environment.value)}.sdc.dot.gov.platform.terraform"
    key    = "api/terraform.tfstate"
  }
  defaults = {
    enroll_api_url = ""
  }
}
