# Teswirim — iOS-клиент для makalam.com и teswirler.com

Нативное приложение на SwiftUI (iOS 17+). Основной язык интерфейса — туркменский, дополнительный — русский
(`Teswirim/Resources/Localizable.xcstrings`, 97 строк, `developmentRegion = tk`).
Внешний вид повторяет makalam.com: палитра `--mk-*` из CSS сайта (светлая и тёмная тема), плоские строки
с тонкими разделителями, аватары 36 pt, серые метаданные, синий акцент, «таблетки» фильтров, ридер
с обложкой на всю ширину и крупным заголовком. Логотипы сайтов не копировались, иконка приложения своя.

Четыре вкладки: **Pikirler**, **Makalalar**, **Ýaz**, **Hatlar**. У каждой вкладки свой `NavigationStack`.
Путь навигации и позиция прокрутки (`scrollPosition(id:)`) хранятся в `TabRouter` внутри `AppModel`,
поэтому переключение вкладок их не сбрасывает.

## Сборка

### macOS (Xcode 16+)

```bash
open Teswirim.xcodeproj           # схема "Teswirim" общая (xcshareddata)
xcodebuild -project Teswirim.xcodeproj -scheme Teswirim \
  -destination 'platform=iOS Simulator,name=iPhone 16' build test
```

Проект использует синхронизируемые папки Xcode 16 (`objectVersion 77`): новые файлы в `Teswirim/` и
`TeswirimTests/` подключаются автоматически. Для локальной подписи скопируйте `Config/Local.xcconfig.example`
в `Config/Local.xcconfig` и задайте `DEVELOPMENT_TEAM`.

### GitHub Actions и TestFlight

Workflow **iOS** запускается на PR, при push в `main` и вручную. Он использует `macos-26` и Xcode 26.5,
запускает XCTest на iPhone 17, отдельно собирает Release для iPhone без подписи и сохраняет `ios-test-results`
с `.xcresult` на семь дней. Версия и bundle ID приложения заданы в `Config/App.xcconfig`.

Для TestFlight нужна отдельная карточка **Teswirim** в App Store Connect с bundle ID `dev.pirnazar.teswirim`.
В **Settings → Secrets and variables → Actions** задайте переменную `APPLE_TEAM_ID` и секреты `ASC_KEY_ID`,
`ASC_ISSUER_ID` и `ASC_PRIVATE_KEY`. Последний содержит полный текст `.p8` командного ключа App Store Connect
с правами на подпись и загрузку сборки. Подробности в [документации Apple](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/).

Первую загрузку запустите через **Actions → iOS → Run workflow** из `main` с `upload_to_testflight`.
Поле `app_version` можно оставить пустым, чтобы использовать `MARKETING_VERSION`. После прохождения проверок
workflow создаёт подписанный архив, сверяет bundle ID, версию и манифест конфиденциальности, затем загружает
сборку в App Store Connect. Номер сборки состоит из номера запуска и номера попытки. Чтобы загружать каждую
успешную сборку из `main` автоматически, установите переменную `TESTFLIGHT_ENABLED` в `true`.

### Windows / Linux: ядро без UI

Модели, оба API-клиента, слияние лент, декодер turbo-stream, разбор HTML и логика публикации и чатов
не зависят от UIKit. `Package.swift` собирает их отдельно:

```powershell
Tools\swift-win.cmd test --build-system native          # 25 unit-тестов
Tools\swift-win.cmd run --build-system native LiveCheck  # живые анонимные запросы к обоим сайтам
```

`swift-win.cmd` поднимает окружение Visual Studio (vcvars64): без него Swift 6.4 на Windows не находит
`stdlib.h`. Флаг `--build-system native` нужен потому, что новый бэкенд Swift Build на этой машине падает
на модуле `_Builtin_intrinsics`. На macOS и Linux достаточно `swift test` / `swift run LiveCheck`.

## Структура

| Папка | Что внутри |
| --- | --- |
| `Teswirim/Core` | `Models` (всё адресуется парой «сайт + ID»), `FeedMerger` и `FeedController` (слияние лент), `TurboStream`, `HTMLBlocks`, `HTTP` (отдельный `URLSession` и cookie-jar на каждый сайт), `SecretStore`, `Coordinators` (черновики, публикация, отправка в чат), `FeedSnapshotStore` (копия ленты для мгновенного запуска), `Activity` (уведомления: модель и `ActivityPlanner`) |
| `Teswirim/API` | `TeswirlerClient`, `MakalamClient`: два независимых клиента и две независимые сессии |
| `Teswirim/Platform` | `KeychainStore`: токены и cookie, по одному элементу Keychain на сайт |
| `Teswirim/UI`, `Teswirim/App` | SwiftUI-экраны, тема, `AppModel`, `RemoteImage` (кэш картинок), `NotificationService` (проверки и локальные уведомления) |
| `Config` | `App.xcconfig` (версия, bundle ID), `Teswirim-Info.plist` (фоновое обновление) |
| `TeswirimTests` | XCTest (запускаются и в Xcode, и через SwiftPM); фикстуры — реальные анонимные ответы сайтов от 22.11.2026 |
| `Tools` | `LiveCheck` (живая проверка чтения), `probe_auth.py` (проверка API с входом, запускаете вы сами), `swift-win.cmd` |

## Как устроены сайты (исследовано 22.11.2026)

**Teswirler**: REST API на NestJS (`https://api.teswirler.com`, ответы в обёртке `{"data": …}`).
- `GET /pikirler?sort=latest&take≤50&cursor=…` и `GET /blogs?sort=latest&cursor=…` дают хронологические
  ленты с курсором `(createdAt|publishedAt, id)`. Без `sort=latest` лента сортируется по лайкам.
- Тип материала определяется эндпоинтом: `/pikirler` — короткие посты, `/blogs` — статьи (HTML в `body`).
- Авторизация: `POST /auth/login {identifier, password}` с `X-Auth-Transport: cookie` → `accessToken`
  плюс refresh в httpOnly-cookie, `POST /auth/refresh`. Так же работает Telegram-бот
  (`D:\Projects\Teswirler\bot\bot.py`).
- Google-вход — серверный redirect-flow сайта (`/auth/google` → Google → `api…/auth/google/callback` →
  `teswirler.com/auth/callback`, см. `bot/docs/google-login.md`). Сессия остаётся в cookie браузера,
  и передать её нативному приложению нечем.

**Makalam**: публичного REST API нет. Сайт — React Router (SSR) поверх Django. Данные страниц отдают
route-loaders по адресам `*.data` в формате turbo-stream; для него в приложении написан свой декодер.
- Анонимно доступна только лента `for_you` (`GET /_.data`, затем `GET /feed/page/?source=for_you&cursor=…`,
  20 постов на страницу). Она **ранжирована по популярности, а не хронологическая**, курсор подписан сервером.
  Хронологических лент (`following`, профиль) без входа нет.
- Статья — это пост с вложенным объектом `article`. Тип материала определяется по `post.article != null`.
  Отдельного публичного списка статей нет (поиск требует запроса), поэтому статьи Makalam берутся из той же
  ленты `for_you`, и их там немного.
- Пост и ответы: `GET {path}.data`. Статья (HTML `content`) вместе с обсуждением: `GET {article.path}_.data`.
- Вход: форма страницы `/login/` (маршрут React Router `routes/login`). Живым запросом проверено, что
  `GET /login/_.data` ставит cookie `csrftoken` и отдаёт `csrfToken`, а форма отправляет поля
  `csrfmiddlewaretoken`, пустую ловушку для ботов `website`, `username` и `password`. По модулю маршрута
  ответ при ошибке — `{errors, wrongLogin, username, stamp, limit}`, при успехе — редирект. Приложение
  отправляет форму в `POST /login/_.data`, сохраняет cookie-сессию Django в Keychain и подтверждает вход
  по `user` в корневом загрузчике. При запуске сессия перепроверяется, истёкшая сбрасывается. Выход —
  `POST /logout/`. Успешный вход с аккаунтом не выполнялся.
- Публикация (`POST /posts/action {intent:"create", key, posts:[…]}`, `key` служит ключом идемпотентности),
  фото (`POST /posts/upload`) и чаты (`/chat-api/conversations…`, `client_id` идемпотентен, заголовок
  `X-Chat-User`) восстановлены по JS веб-клиента. Это внутренние cookie+CSRF-маршруты сайта, а не API,
  и с тестовым аккаунтом они не проверялись.

## Возможности по сайтам

Обозначения: ✅ проверено живым запросом · ☑️ подтверждено работающим кодом (бот Teswirler) ·
🔎 найдено в коде веб-клиента сайта, живьём не проверялось · ⛔ интерфейса нет.

| Функция | Teswirler | Makalam | В приложении |
| --- | --- | --- | --- |
| Лента коротких постов без входа | ✅ `GET /pikirler?sort=latest` (хронология, курсор) | ✅ `/_.data` + `/feed/page/` (только ранжированная `for_you`) | Включено для обоих |
| Лента статей без входа | ✅ `GET /blogs?sort=latest` | ✅ статьи внутри `for_you` (мало, не по времени) | Включено для обоих |
| Пост и ответы | ✅ `GET /pikirler/{id}`, `/comments` (skip/take) | ✅ `{path}.data`, догрузка `/posts/list?source=replies` 🔎 | Включено |
| Профиль | ✅ `GET /users/{username}` (без входа; e-mail и дата рождения в ответе есть, приложение их не читает) | ✅ `GET /@{user}/_.data`: `profile`, `privacy`, первая страница | Включено |
| Посты профиля | ✅ `/pikirler/user/{u}`, `/blogs/user/{u}`, `{items, hasMore}`, страницы через `skip` | ✅ `?tab=replies` или `reposts`, дальше `/feed/page/?source&username&cursor` | Вкладки: Teswirler — посты, статьи; Makalam — посты, ответы, репосты |
| Репосты | ⛔ на сайте нет | ✅ во вкладке профиля: `reposted_by`, `reposted_date` | Строка «↻ Имя repost etdi» над постом |
| Видео | ✅ `images[{type: VIDEO}]`, mp4 | ⛔ в ленте не встречалось | Кадр-превью, плеер на весь экран |
| Опросы | ✅ `poll{options[{text, votesCount}], totalVotes}` | 🔎 `poll{options[{text, percent, is_winner}], total_votes, ends_at}` | Результаты, без голосования |
| Цитаты, ссылки, матчи | — | ✅ `quote`, 🔎 `link_preview{url, domain, title, image}`, ✅ `match` | Карточки под постом |
| Статья и комментарии | ✅ `GET /blogs/{slug}`, `GET /blogs/{id}/comments` | ✅ `{article.path}_.data` (обсуждение вложено) | Включено, нативный ридер |
| Вход по логину и паролю | ☑️ `/auth/login`, `/auth/refresh`, `/auth/me` | ✅ форма и токен `/login/_.data`, 🔎 ответ action | Включено на обоих |
| Вход через Google | ⛔ нет обмена кода для приложений | ⛔ то же | Показано понятное состояние |
| Публикация pikir | 🔎 `POST /pikirler {content, images, poll, mentionedUserIds}` | 🔎 `POST /posts/action intent=create` | Teswirler: включено*. Makalam: выключено |
| Фото в pikir | 🔎 `POST /uploads?folder=teswirs`, до 4 файлов, ≤ 5 МБ | 🔎 `POST /posts/upload`, до 6 файлов, ≤ 10 МБ | Как публикация |
| Лимит текста | ⛔ клиентского лимита нет, проверяет сервер | ✅ 500 символов (`postRules` из root-loader) | Показывается в форме |
| Проверка после потерянного ответа | 🔎 `GET /pikirler/user/{username}`, сверка текста и времени | 🔎 профиль `/@user/_.data`; повтор безопасен благодаря `key` | Реализовано |
| Список диалогов | ☑️ `GET /conversations?skip&take` | 🔎 `GET /chat-api/conversations?folder=primary/requests&cursor` (модуль API чата сайта; 403 без входа) | Включено на обоих |
| История чата | 🔎 `GET /conversations/{id}/messages?take&cursor` | 🔎 `…/messages?limit&before_seq` → `{results, has_more_before}` | Включено на обоих |
| Отправка ответа | ☑️ `POST /conversations/{id}/messages {content}` | 🔎 `POST …/messages {client_id, kind, text, reply_to_seq, attachment_ids}` + `X-Chat-User` | Включено на обоих |
| Вложения, ответы, реакции в чате | 🔎 `attachmentUrl`+`attachmentType`, `parentMessage`, `reactions` | 🔎 `attachments[{url, thumb_url}]`, `reply_to`, `reactions` | Показываются |
| Новый диалог из профиля | 🔎 `POST /conversations/with/{userId}` | 🔎 `POST /chat-api/conversations {username}` | Кнопка «Hat ýaz» |
| Непрочитанные | 🔎 `isUnread` / `lastMessage` | 🔎 `unread_count`, `has_unread` | Показываются, если пришли |
| Отметка о прочтении | 🔎 `POST /conversations/{id}/read` | 🔎 `POST …/read {seq}` | Вызывается при открытии чата |
| Список уведомлений | ☑️ `GET /notifications?skip&take` (бот), `GET /notifications/unread-count` ✅ существует (401 без входа) | 🔎 `/notifications/page/?filter&cursor`, счётчики `unreadCount`, `chatUnread` в root-loader | Локальные уведомления, см. ниже |
| Push на устройство | ⛔ нет регистрации device token | ⛔ только Web Push для браузера (`/notifications/push/`, VAPID) | Нет; вместо него проверки из приложения |

\* Публикация в Teswirler использует тот же REST API и тот же токен, что и подтверждённые ботом эндпоинты.
Сам вызов `POST /pikirler` с тестовым аккаунтом ещё не выполнялся, см. «Что осталось проверить».

**Чаты Makalam** раньше были выключены как непроверенные, поэтому в приложении вместо списка была заглушка.
Теперь они работают через API чата самого сайта. Эндпоинты и поля взяты из его модуля `api-*.js`:
`listConversations`, `listMessages`, `sendMessage`, `markRead`, `createConversation`. Записи сайт привязывает к
пользователю заголовком `X-Chat-User` с числовым id. Веб-клиент берёт этот id из `sub` токена
`POST /chat-api/realtime/token`, приложение делает так же. На ответ 409 `user_mismatch` приложение показывает
понятную ошибку и запрашивает новый токен. С аккаунтом это ещё не проверялось.

Публикацию постов в Makalam можно включить для проверки только в DEBUG-сборке: «Hasaplar» → «Synag (DEBUG)» →
переключатель, затем перезапуск приложения. В Release они всегда выключены.

### Каких серверных интерфейсов не хватает

**Makalam**
1. Публичный API с токенами вместо cookie+CSRF-маршрутов веб-приложения: вход, `GET /me`, создание поста,
   загрузка фото, чаты.
2. Хронологическая анонимная лента (`source=latest`) и отдельный список статей с курсором.
   Без этого склейка с Teswirler не может гарантировать порядок для постов Makalam (см. ниже).
3. Вход через Google для нативных клиентов: OAuth с PKCE и redirect на custom scheme / universal link
   с одноразовым кодом, который приложение обменивает на токены.

**Teswirler**
1. Обмен одноразового кода на сессию после Google-входа для нативного клиента. Это та же схема, что
   предложена в `bot/docs/google-login.md`: страница подтверждения на сайте → код → обмен server-to-server
   или через приложение с PKCE.
2. Идемпотентность `POST /pikirler` и `POST /conversations/{id}/messages` (заголовок `Idempotency-Key` или
   поле `clientId`). Сейчас после потерянного ответа приложение ищет пост в профиле, а для сообщения
   перечитывает историю. Без ключа повтор может создать дубль, поэтому автоматически он не делается.
3. Опубликованное ограничение длины pikir, например в ответе `/auth/me` или в конфиге.

**Оба сайта: настоящие push-уведомления.** Сейчас ни один сайт не умеет отправлять push в iOS-приложение.
Нужны:
- эндпоинт регистрации устройства, например `POST /devices {apnsToken, platform: "ios", bundleId}` и `DELETE` при выходе;
- отправка через APNs с ключом `.p8` аккаунта разработчика (team ID, key ID), на тех же событиях, что уже
  создают уведомления на сайте. У Makalam это `/notifications/push/` для Web Push, у Teswirler — `/notifications`;
- в приложении — capability Push Notifications и `registerForRemoteNotifications`.

После этого локальные проверки можно оставить как запасной путь.

## Как сделаны требования

- **Склейка лент** (`FeedMerger`). У каждого сайта своя позиция пагинации. Элемент показывается, только
  когда ни один ещё не исчерпанный источник уже не может прислать что-то новее. Граница источника — самая
  старая дата, которую он уже отдал (включая отфильтрованные элементы). «Горизонт» — максимум этих границ.
  Догружается источник, который сейчас держит горизонт. Размер страниц у сайтов разный (Teswirler 20,
  Makalam 20, в тестах 5 против 20), на порядок это не влияет. Дубликаты отсекаются по `ItemKey(site, id)`.
  Упавший источник не держит ленту: показывается второй сайт и плашка «Makalam elýeterli däl» с кнопкой
  «Gaýtala», а после повтора посты вливаются по местам. Фильтр «Hemmesi / Makalam / Teswirler» учитывает
  только выбранные источники.
  *Ранжированная лента Makalam.* Её страницы перемешаны по датам: живая проверка показала, что на второй
  странице есть посты новее, чем на первой. Поэтому Makalam не держит горизонт, пока у фильтра есть
  хронологический источник: его граница ничего не говорит о следующих страницах, а ожидание делало ленту
  медленной. Во вкладке Makalalar статьи Teswirler из-за этого ждали страниц Makalam, где статей почти нет.
  Makalam догружается параллельно с Teswirler, когда его запас ниже 5 постов. Если пост Makalam пришёл поздно
  и встал бы между строками, которые уже на экране, он не вставляется под пальцем. Он ждёт за плашкой
  «Ýene N ýazgy»: нажатие прокручивает наверх и вливает такие посты по местам, pull-to-refresh тоже.
  Строки на экране меняются только добавлением в конец. Гарантия «не пропустить более свежий пост» для
  Makalam невозможна без хронологического API.
- **Прокрутка без рывков.** Рывки у верха ленты давали три вещи. `LazyVStack` пересчитывал оценённую высоту
  строк при обратной прокрутке и поправлял смещение. `scrollPosition(id:anchor: .top)` якорил верхний
  пост и спорил с закреплённым заголовком и pull-to-refresh. Поздние посты Makalam вставлялись над видимыми.
  Теперь лента — `List` (коллекция с реальными размерами ячеек), фильтр стоит над списком, якоря нет: вкладка
  жива внутри `TabView`, поэтому позиция сохраняется и так. Картинки и сетка фото имеют фиксированную высоту
  до загрузки, вложенный `LazyVGrid` убран.
- **Скорость.** Каждый запрос к сайтам отвечает за 1–2 с (TTFB 0,7–1,4 с). Что сделано:
  - верх обеих лент сохраняется на диск, при запуске он показывается сразу с пометкой «Täzelenýär…»,
    пока грузятся первые страницы (`FeedSnapshotStore`, не старше 3 дней);
  - Pikirler и Makalalar листают одну и ту же ленту Makalam, поэтому сырые страницы общие
    (первая кэшируется на 15 с, остальные на 2 мин); вкладка Makalalar открывается за 0,4 с вместо ещё
    одного запроса;
  - ранжированный источник не тормозит хронологический и грузится параллельно;
  - следующая страница запрашивается за 6 строк до конца;
  - картинки: дисковый `URLCache` (400 МБ), уменьшение до размера на экране вне главного потока, кэш
    декодированных картинок и один запрос на URL (`ImagePipeline` вместо `AsyncImage`).
- **Профили.** Нажатие на аватар, имя, @упоминание, автора репоста или ссылку вида `makalam.com/@user` /
  `teswirler.com/@user` открывает профиль на сайте этого автора. В профиле есть обложка, аватар, описание,
  счётчики, вкладки с бесконечной прокруткой, «Hat ýaz» (если у этого сайта есть вход и чат) и «Saýtda aç».
  У закрытых профилей Makalam показывается замок.
- **Медиа.** Раньше видео Teswirler (mp4 в `images` с `type: VIDEO`) отбрасывались при разборе. Теперь у видео
  кадр-превью (`AVAssetImageGenerator`) и плеер на весь экран. Фото открываются в просмотрщике: листание,
  масштабирование щипком и двойным касанием. Для плиток в ленте Makalam берётся уменьшенная версия
  (`small.url`), а одиночное фото сохраняет свои пропорции. Под постом показываются опросы, цитаты, карточки
  ссылок и футбольные матчи.
- **Чат.** Разделители по дням, имя отправителя в группах, вложения (фото и видео открываются на весь экран),
  цитата сообщения, на которое отвечают, реакции, удалённые сообщения, копирование. По аватару в шапке
  открывается профиль собеседника.
- **Уведомления.** Ни один сайт не отправляет push в iOS-приложения (таблица выше). Приложение само проверяет
  каждый аккаунт, в который выполнен вход: раз в минуту, пока оно открыто, и в фоне через
  `BGAppRefreshTask`, когда iOS выделит время. Обычно это раз в 15 минут и реже, а после принудительного
  закрытия приложения не происходит. Teswirler: `GET /notifications`, по одному уведомлению на каждое новое
  непрочитанное, тексты как у бота: «Täze halanma», «Täze teswir ýa-da jogap» и т. д. Makalam отдаёт только
  счётчики, поэтому уведомление приходит, когда растёт `unreadCount`. Чаты обоих сайтов: когда растёт число
  непрочитанных диалогов. Первая проверка после включения только запоминает текущее состояние, старое не
  объявляется. Включается в «Hasaplar → Bildirişler»; нажатие открывает чат, сайт или ссылку уведомления.
  Логика решения, что объявлять, вынесена в `ActivityPlanner` и покрыта тестами.
- **Ýaz.** Первым идёт выбор сайта (сегменты Makalam/Teswirler). Затем активный аккаунт выбранного сайта
  или кнопка «… saýtyna gir», лимит, фото и поля. На кнопке написан адресат: «Teswirler saýtynda çap et» /
  «Опубликовать в Teswirler». Черновик хранится отдельно для каждого сайта (Application Support) и
  сохраняется при каждом изменении, при ошибке и при уходе на вход. Двойное нажатие блокируется фазой
  `.publishing`. При потерянном ответе (`APIError.uncertain`) приложение сначала ищет пост и только потом
  предлагает решение. Подтверждённый пост открывается и добавляется в Pikirler.
- **Hatlar.** Диалоги хранятся по `ConversationKey(site, id)`, поэтому одинаковый ник или ID на двух
  сайтах дают две строки. В чате показаны источник и «@account hökmünde · Teswirler». История и отправка
  идут через клиент сайта диалога (`ChatSendCoordinator`). Статус («Iberilýär…», ✓, ошибка с повтором,
  «Serwer jogap bermedi») берётся из ответа сервера; при потере ответа история перечитывается.
- **Секреты.** Пароль уходит только выбранному сайту и нигде не сохраняется. Токены и cookie хранятся
  в Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), отдельно для каждого сайта. Публичные
  ленты работают без входа. Моковых данных в приложении нет: фейковые клиенты есть только в тестах.

## Проверки, которые реально выполнены (Windows 11, Swift 6.4, 22.11.2026)

| Проверка | Как | Результат |
| --- | --- | --- |
| Анонимные API обоих сайтов | curl + разбор JS веб-клиентов | Эндпоинты и поля из таблицы выше |
| Синтаксис всех 42 Swift-файлов | `swiftc -parse` | OK |
| Сборка ядра | `swift build --build-system native` | OK |
| Unit-тесты | `Tools\swift-win.cmd test --build-system native` | **49/49 пройдено** |
| — смешанная пагинация | `testMixedPaginationNeverSkipsFresherPosts`: 5 против 20 на страницу, разная плотность; на каждом шаге видимая лента — точный префикс истинного порядка | ✅ |
| — одинаковые ID с разных сайтов | `testSameIDOnBothSitesStaysTwoItemsAndDuplicatesCollapse`, `testConversationMappingKeepsSitesApart`, `testReplyGoesToTheConversationOfItsOwnSite` | ✅ |
| — сбой одного источника | `testOneSourceDownShowsTheOtherAndRetryMergesIn` | ✅ |
| — сохранение черновика | `testDraftIsSavedPerSiteAndSurvivesReload` (текст, фото, ключ повтора; раздельно по сайтам) | ✅ |
| — публикация на выбранный сайт | `testPublishGoesOnlyToTheSelectedSite`, `testLostResponseChecksForThePostBeforeRetry`, `testTextLimitIsCheckedPerSite` | ✅ |
| — ответ в нужный диалог и статус по серверу | `testReplyGoesToTheConversationOfItsOwnSite`, `testChatStatusComesFromServerAnswer` | ✅ |
| — вход Makalam | `testMakalamLoginLoader` (живой ответ `/login/_.data`), `testMakalamLoginFormFields`, `testMakalamLoginActionResults` | ✅ |
| — ранжированная лента без рывков | `testRankedLateItemAboveScreenIsHeldUntilRevealed`, `testRankedSourceDoesNotHoldBackChronologicalOne`, `testLoadMoreFetchesRankedSourceInParallelWhenItsBufferIsLow` | ✅ |
| — мгновенный старт | `testSnapshotIsShownUntilFirstPagesArrive` | ✅ |
| — уведомления | `ActivityTests`: первая проверка ничего не объявляет, каждое новое — один раз, много — сворачиваются, сайты раздельно, разбор полей Teswirler и счётчиков Makalam | ✅ |
| — профили, репосты, медиа, чат | `RichContentTests`: видео и опрос Teswirler, профиль Teswirler (e-mail не читается), профиль и вкладка репостов Makalam (живые ответы), цитаты, матч, уменьшенные фото, id чата из токена, поля сообщений обоих сайтов | ✅ |
| — разбор реальных ответов | `ParsingTests` на сохранённых фикстурах обоих сайтов | ✅ |
| Живые запросы через клиенты приложения | `LiveCheck` | **Все проверки пройдены**: по 20 постов на странице у каждого сайта; страница 2 без пересечений; пост с ответами; статьи с разбором HTML (45 и 29 блоков); склеенная лента из 119 постов (Makalam 39, Teswirler 80) отсортирована и без дублей; запись без сессии отклоняется локально, а маршруты Makalam выключены. Повтор после изменений: первые строки Pikirler за 1,2 с, Makalalar за 0,4 с (20 строк; раньше статьи ждали Makalam); за 4 догрузки 123 строки, 11 поздних постов Makalam ждут за плашкой; уведомления без входа не запрашиваются |
| Задержки сайтов | `curl -w` по 3 раза | `makalam.com/_.data` 1,0–1,8 с, `api.teswirler.com/pikirler` 1,2–3,3 с, следующие страницы Makalam 1,3–2,2 с; страница 2 Makalam содержит посты новее страницы 1 |

Вход и запись под аккаунтом не выполнялись. Тестовых аккаунтов в этой сессии не было, а входить
под личными аккаунтами в production я не стал.

## Что осталось проверить на macOS

1. Сборка в Xcode и запуск в симуляторе. SwiftUI-слой (`Teswirim/UI`, `App`, `Platform`) на Windows проверен
   только синтаксически: типы SwiftUI и UIKit не проверялись.
2. `xcodebuild … test`: те же 49 тестов внутри app-хоста.
3. В симуляторе вручную:
   - пролистать Pikirler до 5+ страниц, переключая фильтры и вкладки; позиция и путь должны сохраниться;
   - выключить сеть, обновить ленту, включить и нажать «Gaýtala» у одного источника;
   - открыть пост и статью обоих сайтов, проверить ссылки, картинки и «Paýlaş» (каноническая ссылка);
   - во вкладке Ýaz начать текст для Makalam и Teswirler, перезапустить приложение: черновики должны остаться;
   - прокрутка: быстро пролистать вниз на 5+ страниц и резко вернуться к самому верху, потянуть для обновления.
     Рывков быть не должно; при появлении «Ýene N ýazgy» нажать её: список наверху, посты на местах;
   - профили: нажать на аватар, имя, @упоминание; во вкладке «Repostlar» профиля Makalam (например `@festus`)
     должны быть чужие посты со строкой «… repost etdi»;
   - медиа: пост Teswirler с видео (превью, воспроизведение), опрос, цитата в Makalam, листание и масштаб фото;
   - чаты Makalam под своим аккаунтом: список, история, отправка, «Hat ýaz» из профиля;
   - перезапуск: лента показывается сразу из сохранённой копии с «Täzelenýär…», затем обновляется без дублей;
   - уведомления: «Hasaplar → Bildirişler», разрешить. Фоновую проверку можно вызвать на паузе отладчика:
     `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"dev.pirnazar.teswirim.refresh"]`. На реальном устройстве проверить с тестовым аккаунтом:
     лайк или ответ с другого аккаунта → уведомление в течение минуты при открытом приложении.
4. С **тестовым** аккаунтом Teswirler:
   - сначала `python Tools/probe_auth.py teswirler`: печатает только названия полей `/auth/me`,
     `/conversations`, `/messages`;
   - вход в приложении, публикация pikir с фото (ушла только в Teswirler, открылся новый пост);
   - режим «Network Link Conditioner → 100% Loss» во время отправки: проверка поиска поста;
   - ответ в диалог, статус ✓; одинаковый ник на Makalam не должен затрагиваться.
5. С **тестовым** аккаунтом Makalam: вход в приложении (неверный пароль → «Giriş başartmady»; верный →
   аккаунт в «Hasaplar», после перезапуска сессия сохраняется; выход). Затем `python Tools/probe_auth.py makalam`,
   DEBUG-переключатель и сценарии публикации и чатов. Если всё подтвердится, в `MakalamClient.init` поменять `unverified` на `.available` для публикации, фото и чатов
   и обновить таблицу.
6. Доступность: VoiceOver на карточках и Dynamic Type (тексты заданы фиксированным кеглем, как на makalam.com;
   при необходимости перевести на `relativeTo:`).

## Безопасность локальных файлов

`data.txt` в корне проекта содержит логины и пароли. Файл внесён в `.gitignore` и не входит в Xcode-таргеты,
но его лучше удалить и сменить эти пароли: они были переданы открытым текстом. Для проверок нужны отдельные
тестовые аккаунты.
