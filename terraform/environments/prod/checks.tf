# -----------------------------------------------------------------------------
# check blocks (Terraform >= 1.5) run on every plan/apply and report WARNINGS,
# never block. Use them for "this is probably wrong" signals; use variable
# validation or preconditions for hard rules.
# -----------------------------------------------------------------------------

check "environment_guard_rails" {
  assert {
    condition     = var.environment != "prod" || (var.enable_nat_gateway && !var.single_nat_gateway)
    error_message = "prod should run one NAT gateway per AZ; a single NAT is a single point of failure."
  }

  assert {
    condition     = var.environment != "prod" || var.kms_deletion_window_days == 30
    error_message = "prod KMS keys should use the maximum 30-day deletion window."
  }

  assert {
    condition     = var.environment != "prod" || length(var.alarm_email_endpoints) > 0
    error_message = "prod has no alert subscribers; nobody will hear the alarms."
  }
}
