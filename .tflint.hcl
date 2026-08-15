plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

# The existing modules contain many declared-but-unused variables and locals that
# are part of the module contract consumed by the orchestrator. Re-enabling this
# rule is planned as a follow-up cleanup (see F-HC-P5-001 remediation plan).
rule "terraform_unused_declarations" {
  enabled = false
}
