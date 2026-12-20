<h1 align="center">
  <img src="docs/icon.png" width="104" height="104" alt="">
  <br>
  Clips
</h1>

<p align="center">История буфера обмена и шаблоны для macOS</p>

<p align="center">
  <strong><a href="https://github.com/wastrel-g/Clips/releases/latest/download/Clips-Installer.zip">Скачать Clips для Mac</a></strong>
  <br>
  <sub>macOS 13 и новее на Apple Silicon, macOS 14 и новее на Intel</sub>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/dark-panel.png">
    <img src="docs/light-panel.png" alt="Поиск по истории Clips с текстом, ссылкой, цветом и файлом" width="458">
  </picture>
</p>

Чтобы вернуться к ссылке, которую вы скопировали несколько минут назад, нажмите <kbd>⇧⌘V</kbd> и введите часть адреса. Выберите ссылку стрелками и нажмите <kbd>Return</kbd>. Если автовставка выключена, нажмите <kbd>⌘V</kbd> в нужном поле.

## Установка

1. Распакуйте [Clips-Installer.zip](https://github.com/wastrel-g/Clips/releases/latest/download/Clips-Installer.zip) и откройте «Установка Clips».
2. Перетащите Clips на папку «Программы» или нажмите <kbd>Return</kbd>.
3. Нажмите «Открыть Clips». В строке меню появится значок буфера обмена.

Если macOS запросит доступ к буферу, разрешите чтение для записи истории. Для автоматической вставки откройте «Основные» в Clips и нажмите «Разрешить». Вставка через <kbd>⌘V</kbd> работает без универсального доступа.

Сборка подписана локально без Developer ID и нотариального заверения Apple. Если macOS покажет предупреждение о неизвестном разработчике, ознакомьтесь с [рекомендациями Apple](https://support.apple.com/ru-ru/guide/mac-help/mh40616/mac). Образ диска, архив приложения и контрольные суммы доступны [на странице релиза](https://github.com/wastrel-g/Clips/releases/latest).

## Поиск и шаблоны

| Клавиши | Действие |
| --- | --- |
| <kbd>⇧⌘V</kbd> | Искать в истории и шаблонах |
| <kbd>⌃⌘V</kbd> | Открыть историю |
| <kbd>⇧⌘B</kbd> | Выбрать шаблон |
| <kbd>⌘</kbd> <kbd>Return</kbd> | Взять текст без форматирования |
| <kbd>Esc</kbd> | Очистить запрос или закрыть панель |

Clips ищет по тексту, ссылкам, именам файлов и надписям на изображениях. В поиске можно набрать пару слов со скопированного скриншота. Распознавание выполняется на Mac.

В шаблонах удобно хранить подписи, адреса и ответы на письма. Включите подстановки, чтобы вставлять текущую дату, текст из буфера или сразу несколько записей из истории.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/dark-editor.png">
    <img src="docs/light-editor.png" alt="Папки и редактирование шаблона ответа на письмо в Clips" width="820">
  </picture>
</p>

Если вы пользовались Clipy, закройте его и выберите «Основные», затем «Перенос из Clipy». Можно [перенести только шаблоны или добавить историю](docs/guide.md#перенос-из-clipy).

## Приватность

История и шаблоны хранятся на Mac в зашифрованном виде. Ключ хранится в Связке ключей. По умолчанию Clips запоминает 30 записей, пропускает конфиденциальные данные с соответствующей меткой и исключает ряд менеджеров паролей. Некоторые приложения не ставят такие метки. Перед копированием секретных данных поставьте запись на паузу.

## Сборка

На Mac с установленными Command Line Tools выполните команды в папке проекта.

```sh
make test
make verify
```

Приложение появится в `build/Clips.app`. Команда `make installer` создаст `build/Clips-Installer.zip`.

[Руководство](docs/guide.md) &nbsp; [English](docs/README.en.md) &nbsp; [Сообщить об ошибке](https://github.com/wastrel-g/Clips/issues)

<p align="center"><sub>Created by <a href="https://github.com/wastrel-g">wstrl</a></sub></p>
