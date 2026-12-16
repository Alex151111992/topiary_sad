# Политика Vault Agent: только чтение секретов проекта, ничего больше.
path "topiary/data/vk"       { capabilities = ["read"] }
path "topiary/data/postgres" { capabilities = ["read"] }
path "topiary/data/redis"    { capabilities = ["read"] }
path "topiary/data/telegram" { capabilities = ["read"] }
