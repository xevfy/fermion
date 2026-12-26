# Fermion

Модифицированный клиент Telegram для iOS (форк [Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS)).

Статус: ранняя стадия, список фич пока не зафиксирован.

## Идентификаторы

- Bundle ID: `xyz.xevfy.fermion`
- Upstream: `TelegramMessenger/Telegram-iOS` (13.0.1)

## Сборка

Проект собирается через Bazel и `build-system/Make/Make.py`.

```bash
python3 build-system/Make/Make.py \
  --cacheDir="$HOME/Projects/Telegram-iOS/.bazel-cache" \
  --overrideXcodeVersion \
  generateProject \
  --configurationPath=build-system/template_minimal_development_configuration.json \
  --disableProvisioningProfiles \
  --xcodeManagedCodesigning
```

Требования берутся из `versions.json`. Первый холодный билд долгий, дальше спасает `--cacheDir`.

## Лицензия

GPLv2 (унаследована от upstream Telegram-iOS).
