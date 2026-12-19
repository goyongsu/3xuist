# 3xuist — сборка и публикация 0.1.3 alpha

Версия: `0.1.3-alpha` · тег: `v0.1.3-alpha` · macOS 14+ · Apple Silicon / Intel.

## 1. Проверка и локальная сборка

Распакуйте GitHub-архив. Внутри одна папка `3xuist`, в которой непосредственно лежат `3xuist.xcodeproj`, `Build.command`, `Build-release.command`, `README.md`, `.github`.

Откройте Терминал. Перетащите папку проекта в Терминал после команды `cd ` или, если она находится в Downloads и названа 3xuist:

```bash
cd ~/Downloads/3xuist
chmod +x Build.command Build-release.command Scripts/build-release.sh
./Build.command
```

Это локальная Debug-сборка для текущего Mac с запуском приложения. Для универсального архивного билда:

```bash
./Build-release.command
```

В Finder откроется `dist`. При успешной сборке в ней:

- `3xuist-0.1.3-alpha-macOS-universal.zip` — содержит ровно один пакет `3xuist.app`;
- `3xuist-0.1.3-alpha-macOS-universal.zip.sha256` — контрольная сумма.

Скрипт проверяет версию, bundle ID, наличие обоих архитектурных срезов, ad-hoc подпись и SHA-256. После этого распакуйте архив приложения, запустите его на Mac и пройдите `Documentation/TEST-0.1.3.md`. **Не меняйте bundle ID**, чтобы сохранить идентификатор локальных настроек и Keychain.

Приложение не подписано сертификатом Developer ID и не нотарифицировано. На других Mac Gatekeeper может предупредить о загрузке. Рекомендуйте локальную сборку из исходников; не отключайте системную защиту ради приложения.

## 2. Создание репозитория

1. Откройте https://github.com/new под своим аккаунтом.
2. Repository name: `3xuist`.
3. Description: `Native macOS client for managing 3x-ui panels and Xray-core`.
4. Public, если цель — открытые релизы и проверка обновлений из приложения. Private тоже возможен, но публичная проверка GitHub Releases без токена тогда не сработает.
5. Если репозиторий новый, оставьте **без** автоматически создаваемых README, .gitignore и LICENSE: они уже есть в архиве.
6. Нажмите Create repository.

Перед публикацией сравните файлы с исходниками, проверьте лицензию MIT и исключения в .gitignore. Не переносите в репозиторий скачанную спецификацию OpenAPI, рабочие журналы, клиентские бэкапы, адреса серверов, токены, пароли и персональные скриншоты. Их нет в подготовленном архиве.

## 3. Загрузка через Git

Из папки проекта (в которой лежит README и .github), для **нового пустого** репозитория:

```bash
git init -b main
git add .
git status --short
git commit -m "Initial alpha release v0.1.3"
git remote add origin https://github.com/goyongsu/3xuist.git
git push -u origin main
```

Используйте GitHub CLI (`gh auth login`) или выбранный вами способ входа, если требуется авторизация. Не вводите пароль/токен в командную строку URL.

Если репозиторий уже существует и содержит коммиты, не выполняйте force push: клонируйте его, перенесите содержимое папки проекта в рабочую папку клона, проверьте изменения `git status` и сделайте обычный коммит.

**Важно:** в корне репозитория должны быть `README.md`, `3xuist.xcodeproj`, `Sources/`, `.github/workflows/build-macos.yml`. Не загружайте папку 3xuist вторым уровнем внутрь репозитория. Скрытые файлы .github и .gitignore должны попасть в коммит. Не коммитьте `dist/` и `.build-release/`.

## 4. Сборка GitHub Actions

1. Откройте вкладку **Actions** репозитория.
2. Выберите **Build macOS Universal**. Workflow автоматически запускается после push в main; для ручного запуска выберите **Run workflow → main → Run workflow**.
3. Откройте нужный запуск, дождитесь зелёного статуса. В случае ошибки откройте шаг **Build and verify Universal release** и скопируйте только обезличенный текст ошибки.
4. Внизу Summary → Artifacts скачайте `3xuist-macOS-universal`. Распакуйте внешний архив артефакта, внутри — ZIP самого приложения и файл SHA-256. Именно внутренний ZIP нужно прикрепить к релизу.

GitHub Actions настроен на `macos-15-intel`, универсальную сборку и актуальные major-версии checkout/upload-artifact. Никаких токенов панели или учётных данных Apple для текущего ad-hoc билда не требуется. Вручную проверьте наличие доступного раннера и квоты Actions; при очереди можно использовать локальный билд из `dist`.

## 5. Тег и Release

После проверки коммита, на котором собран работающий билд:

```bash
git tag -a v0.1.3-alpha -m "3xuist 0.1.3 alpha"
git push origin v0.1.3-alpha
```

Workflow запустится на теге и проверит совпадение VERSION. Можно скачать артефакт этого конкретного запуска, чтобы ZIP соответствовал тегу.

В каталоге с ZIP проверьте контрольную сумму:
```bash
shasum -a 256 -c 3xuist-0.1.3-alpha-macOS-universal.zip.sha256
```

Затем в GitHub: **Releases → Draft a new release**.
- Choose a tag: `v0.1.3-alpha`.
- Release title: `3xuist 0.1.3 alpha`.
- Description: вставьте текст из `Documentation/RELEASE-NOTES-0.1.3-alpha.md`.
- Прикрепите ZIP приложения и SHA-256, а не внешний архив GitHub Actions. GitHub добавит Source code автоматически.
- Отметьте **This is a pre-release**. Сохраните черновик, проверьте содержание и нажмите Publish release только после проверки приложения.

## 6. Проверка обновлений

После публикации релиза перейдите в 3xuist → Обновления. В поле GitHub-репозитория должно быть `goyongsu/3xuist` (можно изменить).
Нажмите «Проверить»: текущая версия 0.1.3 alpha не должна считать этот же релиз обновлением; более старые версии должны увидеть новый релиз, если указывают тот же репозиторий.

## 7. Последующие версии

При изменениях обновите:
- VERSION, MARKETING_VERSION и CURRENT_PROJECT_VERSION в Xcode-проекте;
- User-Agent в PanelAPI.swift и резервное значение AppVersion в Updates.swift;
- README, CHANGELOG и release notes.

Новый тег должен совпадать с VERSION, например v0.1.4-alpha.
Соберите, протестируйте и опубликуйте новый релиз, не перезаписывая уже опубликованные теги без необходимости.
