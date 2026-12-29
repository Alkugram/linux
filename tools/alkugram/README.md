# AlkuGram's build files

| File | What it is |
|---|---|
| `telegram-ios.patch` | AlkuGram's changes to the engine, on `2efda7549bf859b3dbb66d81012616d4b70ec80d` of the branch `loom-macos-pin` of [Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) |
| `loom-names.patch`, `loom-keyring.patch` | changes to `packages/Loom` at its pinned commit |
| `ubuntu-22.04-ld.Dockerfile` | the image that builds the package |
| `make-deb.sh` | makes the `.deb` from the folder that `tools/package-app/package.py` made |

Apply the patches before `tools/engine/stage.py` runs, from the root of the checkout:

```sh
git clone --filter=blob:none --branch loom-macos-pin https://github.com/TelegramMessenger/Telegram-iOS.git submodules/telegram-ios
git -C submodules/telegram-ios checkout 2efda7549bf859b3dbb66d81012616d4b70ec80d
git -C submodules/telegram-ios submodule update --init --depth 1
git -C submodules/telegram-ios apply "$PWD/tools/alkugram/telegram-ios.patch"
git -C packages/Loom apply "$PWD/tools/alkugram/loom-names.patch" "$PWD/tools/alkugram/loom-keyring.patch"
```
