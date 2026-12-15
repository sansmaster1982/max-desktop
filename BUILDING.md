# Сборка MAXIM 1.3.0 Beta 3 для Windows x64

Используйте исходники Beta 3, Windows x64, CPython **3.11.9** и компилятор .NET Framework 4.x из системной папки `Microsoft.NET\Framework64\v4.0.30319`. Чтобы звонить, установите [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/#download).

## Подготовка SDK

В PowerShell скачайте SDK отдельно от папки исходников. Переменная `MAXIM_WEBVIEW2_SDK` действует в текущем окне PowerShell.

```powershell
$dir = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $dir | Out-Null
$file = Join-Path $dir 'webview.zip'
Invoke-WebRequest -UseBasicParsing https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/1.0.4314.35/microsoft.web.webview2.1.0.4314.35.nupkg -OutFile $file
if ((Get-FileHash $file).Hash -ne '90778DEB1B77E36292828B4B5833C9255C27533F40E0DDD55891AE718944EDC4') { throw 'WebView2 SDK SHA-256 mismatch' }
$env:MAXIM_WEBVIEW2_SDK = Join-Path $dir 'sdk'
Expand-Archive -LiteralPath $file -DestinationPath $env:MAXIM_WEBVIEW2_SDK
```

Для запуска звонков из Python выполните один раз из корня проекта `py -3.11 tools/build_call_host.py artifacts`. Скрипт создаст `artifacts\call_host`. Сборка EXE выполняет этот шаг автоматически в своей выходной папке.

## Сборка

Распакуйте исходники в отдельную папку. Откройте PowerShell там, где находятся `run.py` и каталог `tools`. Используйте чистую копию без профилей, кэша, сессий и загруженных модулей MAX.

```powershell
py -3.11 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r tools/requirements-build.lock
.\.venv\Scripts\python.exe tools/build_public.py --source . --out artifacts/build01
```

Для выпуска ZIP с усиленным сжатием Deflate и дополнительного архива 7z добавьте к команде сборки параметр `--seven-zip "C:\Program Files\7-Zip\7z.exe"`. Обе упаковки проходят проверку целостности.

Для каждой сборки укажите новую выходную папку. При повторном запуске замените `build01` на `build02`. В указанной папке появятся следующие файлы.

| Путь | Содержимое |
| --- | --- |
| `dist/MAXIM/MAXIM.exe` | Программа. Для запуска сохраните рядом папку `_internal` со всеми библиотеками. |
| `MAXIM-1.3.0-beta.3-windows-x64.zip` | Переносимая папка `MAXIM` целиком |
| `build.log` и `smoke/selftest.log` | Журналы сборки и проверки запуска |
| `build_receipt.json` | Версии зависимостей, результаты проверок и контрольные суммы исходников, EXE и ZIP |

## Звонки и состав архива

Скрипт собирает MAXIM.CallHost.exe, проверяет SHA-256 двух библиотек из SDK, контролирует наличие мультимедиа Qt и отсутствие Qt WebEngine в архиве. Для сборки нужны три файла панели в `maxclient/ui/calls_web` — `index.html`, `main.mjs` и `session.mjs`. Мини-приложения в EXE отключены.

Сторонний SDK звонков MAX хранится отдельно. Сборка не требует его загрузки. При первом подключении через **Звонки → Подключить звонки → Загрузить** программа получает два файла JavaScript с `web.max.ru` по HTTPS и сверяет обе суммы SHA-256. [Как проверить звонок](README.md#как-позвонить).

## Границы проверки

Скрипт запускает `MAXIM.exe --selftest` с пустым временным профилем. Проверка охватывает окно входа, импорт WebSocket, QR-коды, Qt Multimedia и Dark Message. Обработчик аудита Python блокирует сетевые вызовы через сокеты и открытие файлов в `.local`. Проверка не охватывает все сетевые операции нативных библиотек Qt. Вход в настоящий аккаунт и звонок проверяют отдельно. Не используйте рабочий профиль для самопроверки.

Версии пакетов закреплены в `tools/requirements-build.lock`. Контрольные суммы загружаемых пакетов wheel пока не зафиксированы, поэтому побайтовое совпадение сборок не гарантируется. Для более строгой проверки сохраните версии Python и Qt, соберите проверенные пакеты wheel, запишите их SHA-256 и установите из локального каталога с параметрами `--no-index --require-hashes` и соответствующим списком зависимостей.

## Перед публикацией

- Сверьте состав DLL с [уведомлениями о компонентах](THIRD_PARTY_NOTICES.md), [сведениями о Qt, WebView2 и FFmpeg](Qt_NOTICES.md) и каталогом [third_party_licenses](third_party_licenses/). Для фактических версий проверьте полноту уведомлений и условия предоставления исходников.
- Для автоматической сборки используйте `windows-2022` и Python 3.11.9. Закрепляйте сторонние GitHub Actions по проверенным хешам коммитов. Запускайте сборку после успешных тестов, сохраняйте отчёты и ZIP.
- Публикацию выпуска выполняйте отдельным шагом. EXE этой версии не подписан. Ключи подписи храните в защищённых секретах системы сборки.

