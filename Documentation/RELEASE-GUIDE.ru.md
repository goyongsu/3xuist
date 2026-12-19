# 3xuist — сборка и публикация 0.1.5 alpha

Версия: `0.1.5-alpha` · тег: `v0.1.5-alpha` · macOS 14+ · Apple Silicon / Intel.

## 1. Обновить существующий репозиторий через GitHub Desktop

Скачайте архив `3xuist-0.1.5-alpha-source.zip` в Downloads. В GitHub Desktop выберите существующий репозиторий 3xuist → Repository → Open in Terminal. Сохраните или закоммитьте свои локальные изменения до копирования. Затем:

```bash
tmp=$(mktemp -d)
ditto -x -k "$HOME/Downloads/3xuist-0.1.5-alpha-source.zip" "$tmp" && \
rsync -av "$tmp/3xuist/" ./ && \
git status --short
```

Скрытые файлы `.github` попадут в корень репозитория, `.git` не затрагивается, файлы не удаляются. Проверьте Changes в GitHub Desktop, коммит `SSH diagnostics and sortable clients`, Push origin. Не выполняйте force push.

## 2. Сборка

В Xcode откройте `3xuist.xcodeproj`; или выполните `./Build.command` в корне. Для универсального приложения — `./Build-release.command`. В CI используется `macos-26-intel` и автоматически выбирается самый новый установленный стабильный Xcode 26+; изначально подтверждён Xcode 26.6. Workflow проверяет структуру проекта, тестирует центр обновлений, защитные условия SSH и сортировку и собирает Universal ZIP с SHA-256. После push дождитесь зелёного статуса Actions → Build macOS Universal. Скачайте `3xuist-macOS-universal` из Artifacts, распакуйте внешний архив.

Внутри находятся:

- `3xuist-0.1.5-alpha-macOS-universal.zip`;
- `3xuist-0.1.5-alpha-macOS-universal.zip.sha256`.

В папке с ними выполните:

```bash
shasum -a 256 -c 3xuist-0.1.5-alpha-macOS-universal.zip.sha256
```

Пройдите `Documentation/TEST-0.1.5.md` на Mac. Не меняйте bundle ID `ru.koensu.3xuist`. Универсальный билд подписан ad-hoc, не подписан Developer ID и не нотарифицирован; рекомендуйте локальную сборку из исходников, не отключайте системную защиту.

## 3. Публикация

В GitHub Desktop, History → контекстное меню проверенного коммита → Create Tag `v0.1.5-alpha` → Push tag (или Push origin). Альтернатива через терминал:

```bash
git tag -a v0.1.5-alpha -m "3xuist 0.1.5 alpha"
git push origin v0.1.5-alpha
```

После успешного запуска Actions на теге откройте GitHub → Releases → Draft a new release. Выберите тег `v0.1.5-alpha`, название `3xuist 0.1.5 alpha`, описание из `Documentation/RELEASE-NOTES-0.1.5-alpha.md`. Прикрепите три файла с точными именами:

- `3xuist-0.1.5-alpha-source.zip` (этот архив исходников);
- `3xuist-0.1.5-alpha-macOS-universal.zip`;
- `3xuist-0.1.5-alpha-macOS-universal.zip.sha256`.

GitHub генерирует также Source code (zip/tar.gz), но центр обновлений скачивает только явно прикреплённые release assets. Не добавляйте внешний архив Actions вместо Universal ZIP. Отметьте **This is a pre-release**, опубликуйте после тестирования. Публичный репозиторий нужен для проверки без авторизации.

## 4. Проверить обновление из приложения

1. Оставьте существующую копию 0.1.4 до публикации 0.1.5. В старом приложении Обновления → Проверить: должен появиться релиз v0.1.5-alpha. Откройте его и установите новую версию вручную (предпочтительно локальная сборка).
2. В 0.1.5 откройте Обновления → Обновление приложения… или одноимённый пункт меню приложения. Предварительные релизы включены по умолчанию. Нажмите «Проверить» — текущая версия не считается новой.
3. История релизов → v0.1.5-alpha → скачайте один из ZIP в тестовую папку; проверьте прогресс, проверку SHA-256 при наличии GitHub digest, Finder и историю. Отмена не должна оставлять частично скачанный файл в выбранной папке. Открытие ZIP не автоматическое.
4. Когда выйдет следующий релиз, 0.1.5 увидит его в модальном окне; пока его нет, это проверяется тестами выбора версии в CI. Не создавайте фиктивный релиз и не перезаписывайте опубликованный тег ради теста.

## 5. Следующие релизы

Обновите VERSION, MARKETING_VERSION, CURRENT_PROJECT_VERSION, `AppVersion.releaseChannel` и fallback в Updates.swift, User-Agent в PanelAPI.swift, README, CHANGELOG, тест-план и релизные заметки. Тег должен совпасть с VERSION. Для стабильной версии задайте пустой releaseChannel. Бинарная сборка и тесты требуют macOS с Xcode.
