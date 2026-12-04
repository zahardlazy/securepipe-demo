# Read-only access to the SonarQube scanner token. No other Vault paths.
path "kv/data/ci/sonarqube" {
  capabilities = ["read"]
}
