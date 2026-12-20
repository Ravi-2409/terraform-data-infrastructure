# -----------------------------------------------------------------------------
# import blocks = adopt existing (click-ops) resources into Terraform, reviewed
# in a plan like any other change (Terraform >= 1.5; for_each needs >= 1.7).
#
# Workflow:
#   1. Add the name to legacy_log_group_imports in <env>.tfvars
#   2. terraform plan  -> shows "will be imported" (+ any config differences)
#   3. terraform apply -> the log group is now managed; nothing was recreated
#   4. Leave the entry in place, or remove it from the map AND keep a normal
#      resource definition (deleting both would destroy the resource).
#
# With the default empty map this file imports nothing.
# -----------------------------------------------------------------------------

import {
  for_each = var.legacy_log_group_imports
  to       = aws_cloudwatch_log_group.legacy[each.key]
  id       = each.value
}

resource "aws_cloudwatch_log_group" "legacy" {
  for_each = var.legacy_log_group_imports

  name              = each.value
  retention_in_days = var.log_retention_days
  kms_key_id        = module.kms.key_arn
}
