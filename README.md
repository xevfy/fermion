# Fermion

Modified Telegram client for iOS, forked from [Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS).

Early stage. Feature set is not finalized yet.

## Identifiers

- Bundle ID: `xyz.xevfy.fermion`
- Upstream: `TelegramMessenger/Telegram-iOS` (13.0.1)

## Build

Built with Bazel via `build-system/Make/Make.py`.

```bash
python3 build-system/Make/Make.py \
  --cacheDir="$HOME/Projects/Telegram-iOS/.bazel-cache" \
  --overrideXcodeVersion \
  generateProject \
  --configurationPath=build-system/template_minimal_development_configuration.json \
  --disableProvisioningProfiles \
  --xcodeManagedCodesigning
```

Tool versions are pinned in `versions.json`. The first cold build takes a while; keep `--cacheDir` between builds.

## License

GPLv2 (inherited from upstream Telegram-iOS).
