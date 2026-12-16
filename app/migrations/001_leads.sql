-- Заявки с формы «Заказать индивидуальный топиарий».
-- Содержит персональные данные (имя, телефон): доступ только у роли приложения.
CREATE TABLE leads (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name        text        NOT NULL CHECK (char_length(name) BETWEEN 1 AND 100),
    phone       text        NOT NULL CHECK (char_length(phone) BETWEEN 7 AND 25),
    message     text        NOT NULL DEFAULT '' CHECK (char_length(message) <= 2000),
    created_at  timestamptz NOT NULL DEFAULT now(),
    notified_at timestamptz
);

-- Для периодической задачи sweep: поиск неотправленных уведомлений.
CREATE INDEX leads_unnotified_idx ON leads (created_at) WHERE notified_at IS NULL;
