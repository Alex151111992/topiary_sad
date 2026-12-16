# HashiCorp Vault, одна нода, встроенное хранилище Raft.
# Порт 8200 доступен только во внутренней сети compose (backend, internal: true).

ui            = false
disable_mlock = true   # рекомендуется для Raft; swap на сервере должен быть отключён или зашифрован

storage "raft" {
  path    = "/vault/file"
  node_id = "topiary-vault-1"
}

listener "tcp" {
  address = "0.0.0.0:8200"
  # TLS не включён: трафик не покидает изолированную сеть backend одного хоста.
  # Если Vault будет вынесен на отдельный сервер — обязательно включить TLS.
  tls_disable = true
}

api_addr     = "http://vault:8200"
cluster_addr = "http://vault:8201"
