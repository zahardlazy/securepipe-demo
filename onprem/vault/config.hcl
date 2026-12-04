# Vault server config - plain HTTP inside the lab network; TLS terminates at edge.
# File storage backend (lab scale). No secrets in this file.
storage "file" {
  path = "/vault/data"
}

listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = 1
}

ui            = true
disable_mlock = true
