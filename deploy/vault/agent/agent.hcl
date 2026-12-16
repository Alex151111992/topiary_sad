# Vault Agent: входит по AppRole и рендерит секреты в файлы на tmpfs-томах.
# Каждый сервис монтирует только свой том (см. compose.yaml).

vault {
  address = "http://vault:8200"
  retry { num_retries = -1 }
}

auto_auth {
  method "approle" {
    config = {
      role_id_file_path                   = "/vault/approle/role_id"
      secret_id_file_path                 = "/vault/approle/secret_id"
      remove_secret_id_file_after_reading = false
    }
  }
}

template_config {
  # KV v2 не имеет lease: агент перечитывает секреты раз в 5 минут.
  static_secret_render_interval = "5m"
  exit_on_retry_failure         = false
}

# --- app: VK ID, Postgres (роль приложения), Redis ---
template {
  source      = "/vault/agent/templates/vk_client_id.ctmpl"
  destination = "/render/app/vk_client_id"
  perms       = "0440"
}
template {
  source      = "/vault/agent/templates/vk_redirect_uri.ctmpl"
  destination = "/render/app/vk_redirect_uri"
  perms       = "0440"
}
template {
  source      = "/vault/agent/templates/pg_app_password.ctmpl"
  destination = "/render/app/pg_app_password"
  perms       = "0440"
}
template {
  source      = "/vault/agent/templates/redis_password.ctmpl"
  destination = "/render/app/redis_password"
  perms       = "0440"
}

# --- worker: Telegram, Postgres (роль приложения), Redis ---
template {
  source      = "/vault/agent/templates/telegram_bot_token.ctmpl"
  destination = "/render/worker/telegram_bot_token"
  perms       = "0440"
}
template {
  source      = "/vault/agent/templates/telegram_chat_id.ctmpl"
  destination = "/render/worker/telegram_chat_id"
  perms       = "0440"
}
template {
  source      = "/vault/agent/templates/pg_app_password.ctmpl"
  destination = "/render/worker/pg_app_password"
  perms       = "0440"
}
template {
  source      = "/vault/agent/templates/redis_password.ctmpl"
  destination = "/render/worker/redis_password"
  perms       = "0440"
}

# --- migrate: администратор БД + пароль роли приложения (для синхронизации) ---
template {
  source      = "/vault/agent/templates/pg_admin_password.ctmpl"
  destination = "/render/migrate/pg_admin_password"
  perms       = "0440"
}
template {
  source      = "/vault/agent/templates/pg_app_password.ctmpl"
  destination = "/render/migrate/pg_app_password"
  perms       = "0440"
}
template {
  source      = "/vault/agent/templates/redis_password.ctmpl"
  destination = "/render/migrate/redis_password"
  perms       = "0440"
}

# --- postgres: пароль суперпользователя (используется только при первой инициализации) ---
template {
  source      = "/vault/agent/templates/pg_admin_password.ctmpl"
  destination = "/render/postgres/pg_admin_password"
  perms       = "0440"
}

# --- redis: ACL с SHA-256 пароля, открытый пароль Redis не получает ---
template {
  source      = "/vault/agent/templates/users.acl.ctmpl"
  destination = "/render/redis/users.acl"
  perms       = "0440"
}
