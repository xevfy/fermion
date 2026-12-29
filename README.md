# Fermion

Fermion is an unofficial Telegram client for iOS based on [Telegram-iOS 13.0](https://github.com/TelegramMessenger/Telegram-iOS/commit/f1dd7a2dbd02cbbf513e75d5695d8d36d1cf5838). Open **Settings → Fermion** to find the mod settings. Features are under development.

**Source only.** This publication includes no IPA. There is no app binary to verify against this snapshot. Any future downloads will be listed in [GitHub Releases](https://github.com/xevfy/fermion/releases).

## Review the changes

The [base snapshot](https://github.com/xevfy/fermion/commit/d296c6004744f9eba5d705d099d4190ee21c6d67) retains the project README and omits upstream CI workflows, distribution settings, example provisioning and fake signing files. The next commit contains the Fermion changes. To compare directly with Telegram before running any build scripts, use a fresh checkout.

```sh
git clone --no-recurse-submodules https://github.com/xevfy/fermion.git
cd fermion
git rev-parse HEAD
git fetch --depth=1 https://github.com/TelegramMessenger/Telegram-iOS.git f1dd7a2dbd02cbbf513e75d5695d8d36d1cf5838
git diff --stat f1dd7a2dbd02cbbf513e75d5695d8d36d1cf5838 HEAD
git diff --no-ext-diff --submodule=short f1dd7a2dbd02cbbf513e75d5695d8d36d1cf5838 HEAD
```

Record the full commit ID you reviewed. Check edits to existing Telegram files as well as new files. A few useful starting points are listed below.

- [Menu](submodules/SettingsUI/Sources/FermionMenuCatalog.swift) and [setting defaults](submodules/TelegramCore/Sources/FermionSettings.swift).
- [Local message history](submodules/TelegramCore/Sources/FermionHistoryStore.swift) and [message screenshots](submodules/TelegramUI/Sources/FermionMessageShotController.swift).
- [Text Assist](submodules/SettingsUI/Sources/FermionTextAssistant.swift) sends text and instructions to the configured endpoint when used. [Subscription requests](submodules/SettingsUI/Sources/FermionProxySubscriptionLoader.swift) include a device identifier and OS information. [Lolz integration](submodules/ChatListUI/Sources/FermionLolzAPI.swift) uses an external service.
- Review [.gitmodules](.gitmodules), [Bazel dependencies](MODULE.bazel), the [icon patch](build-system/patches/rules_apple-icons.patch) and [build tools](build-system/Make) too. Bazel downloads a precompiled libXray archive. Its SHA-256 pins the downloaded bytes. Reviewing Swift alone does not cover that dependency.

Anyone signing into a third-party client gives it access to an active session. Inspecting this repository cannot establish which code is inside a separately distributed IPA.

## Local development

The project bundle ID is `xyz.xevfy.fermion`. Use your own identifier and Apple development team for personal signing. Use the Xcode and Bazel versions pinned in [versions.json](versions.json).

From the repository root, initialize the pinned dependencies and apply the icon compatibility patch once. Use a fresh clone with clean submodules.

```sh
git submodule update --init --recursive
git -C build-system/bazel-rules/rules_apple apply --check "$PWD/build-system/patches/rules_apple-icons.patch"
git -C build-system/bazel-rules/rules_apple apply "$PWD/build-system/patches/rules_apple-icons.patch"
mkdir -p build-input
cp build-system/template_minimal_development_configuration.json build-input/local.json
```

[Obtain your own Telegram API credentials](https://core.telegram.org/api/obtaining_api_id). Fill in `api_id`, `api_hash`, `bundle_id` and `team_id` in the ignored `build-input/local.json`. Keep credentials and signing files private. Generate the Xcode project with the upstream Bazel wrapper.

```sh
python3 build-system/Make/Make.py \
  --cacheDir="$HOME/telegram-bazel-cache" \
  generateProject \
  --configurationPath="$PWD/build-input/local.json" \
  --disableProvisioningProfiles \
  --xcodeManagedCodesigning
```

Reuse the cache directory between builds. Device installation requires valid signing for your identifiers. See the [upstream development guide](https://github.com/TelegramMessenger/Telegram-iOS/blob/f1dd7a2dbd02cbbf513e75d5695d8d36d1cf5838/README.md) for additional setup.

For a standalone menu preview on an iOS Simulator, run `python3 tools/fermion_preview.py`. It uses a separate settings store and requires no Telegram login.

## License

GPLv2, inherited from Telegram-iOS. Third-party components retain their respective licenses.
