provider "aws" {
  region = var.aws_region

  # Safety net: refuse to run if the credentials belong to another account
  # (e.g. someone applies dev code with prod credentials).
  allowed_account_ids = [var.account_id]

  # Every taggable resource created through this provider gets these tags.
  # Resource-level tags are merged on top (resource wins on key conflicts).
  default_tags {
    tags = local.common_tags
  }
}
