# Teswirim — iOS-клиент для makalam.com и teswirler.com

Нативное приложение на SwiftUI (iOS 17+). Основной язык интерфейса — туркменский, дополнительный — русский
(`Teswirim/Resources/Localizable.xcstrings`, 307 ключей, `developmentRegion = tk`).
Дизайн построен по Apple HIG: семантические системные поверхности iOS (светлая, тёмная тема и Increase Contrast),
брендовый акцент Caspian Teal-Blue, раздельные неколлидирующие цвета источников (`Makalam` / `Teswirler`),
полная поддержка **Dynamic Type** со связкой шрифтов **SF Pro** (UI и Pikirler) + **New York serif** (карточки и ридер статей),
компактные карточки ленты и нативные жесты (свайп для ответа в чатах, закладок, прочтения уведомлений и удаления чатов).
Логотипы сайтов не копировались, иконка приложения своя.

Четыре вкладки: **Pikirler**, **Makalalar**, **Hatlar**, **Gözleg**. У каждой вкладки свой `NavigationStack`,
сохраняемый в `TabRouter` внутри `AppModel`, поэтому переключение вкладок не сбрасывает стек навигации и позицию
прокрутки. Повторное нажатие на активную вкладку возвращает в корень или прокручивает ленту наверх с обновлением.
Редактор публикации (`ComposeScreen`) открывается модальным экраном из кнопки на панели инструментов
(с индикатором сохранённого черновика).

## Участие в тестировании

Хотите попробовать **Teswirim** на своём iPhone (через TestFlight) и помочь с тестированием?
Напишите мне напрямую — добавлю вас в список тестировщиков и буду рад любым отзывам и найденным багам:

- **GitHub:** [@Pirnazar](https://github.com/Pirnazar) (или откройте [Issue](https://github.com/Pirnazar/teswirim/issues))
- **Makalam / Teswirler:** напишите в личные сообщения автору (`@pirnazar`)

> Для доступа к TestFlight понадобится ваш Apple ID (e-mail), на который придёт приглашение от Apple.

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

Подпись облачная. Архив собирается **без подписи**, а подписывает его для App Store только экспорт: через
API-ключ, облачным сертификатом распространения (cloud-managed distribution certificate). Поэтому CI не создаёт
сертификатов. Раньше архив подписывался автоматически, и на каждой новой машине Xcode выпускал новый сертификат
Apple Development, пока аккаунт не упёрся в лимит Apple: «Your account has reached the maximum number of
certificates». Для облачной подписи ключу App Store Connect нужна роль **Admin**. Сертификаты Apple Development,
которые накопились от прошлых запусков CI, можно отозвать в Certificates, Identifiers & Profiles: CI они больше
не нужны.

Первую загрузку запустите через **Actions → iOS → Run workflow** из `main` с `upload_to_testflight`.
Поле `app_version` можно оставить пустым, чтобы использовать `MARKETING_VERSION`. После прохождения проверок
workflow собирает архив, сверяет bundle ID, версию и манифест конфиденциальности, затем подписывает его при экспорте и загружает
сборку в App Store Connect. Номер сборки состоит из номера запуска и номера попытки. Чтобы загружать каждую
успешную сборку из `main` автоматически, установите переменную `TESTFLIGHT_ENABLED` в `true`.

### Windows / Linux: ядро без UI

Модели, оба API-клиента, слияние лент, декодер turbo-stream, разбор HTML и логика публикации и чатов
не зависят от UIKit. `Package.swift` собирает их отдельно:

```powershell
Tools\swift-win.cmd test --build-system native          # 125 unit-тестов
Tools\swift-win.cmd run --build-system native LiveCheck  # живые анонимные запросы к обоим сайтам
```

`swift-win.cmd` поднимает окружение Visual Studio (vcvars64): без него Swift 6.4 на Windows не находит
`stdlib.h`. Флаг `--build-system native` нужен потому, что новый бэкенд Swift Build на этой машине падает
на модуле `_Builtin_intrinsics`. На macOS и Linux достаточно `swift test` / `swift run LiveCheck`.

## Структура

| Папка | Что внутри |
| --- | --- |
| `Teswirim/Core` | `Models` (всё адресуется парой «сайт + ID»), `FeedMerger` и `FeedController` (слияние лент), `TurboStream`, `HTMLBlocks`, `HTTP` (отдельный `URLSession` и cookie-jar на каждый сайт), `SecretStore`, `Coordinators` (черновики, публикация, отправка в чат), `FeedSnapshotStore` (копия ленты для мгновенного запуска), `Activity` (уведомления и `ActivityPlanner`), `Moderation`, `NotificationRouting`, `Social`, `RichContent`, `Replies`, `Realtime` |
| `Teswirim/API` | `SiteClient`, `TeswirlerClient`, `MakalamClient` (веб-транспорт по умолчанию) и `MakalamRESTClient` (opt-in REST `/api/*`): независимые клиенты и сессии |
| `Teswirim/Platform` | `KeychainStore`: токены и cookie, по одному элементу Keychain на сайт |
| `Teswirim/UI`, `Teswirim/App` | SwiftUI-экраны (`FeedScreen`, `DetailViews`, `SocialSheets`, `ModerationSheet`, `TopicScreen`, `ChatsScreen`, `ChatView`, `ProfileView`, `SearchScreen`, `NotificationsScreen`, `AccountViews`, `ComposeScreen`), дизайн-система `Theme`, `AppModel`, `RemoteImage`, `NotificationService` |
| `Config` | `App.xcconfig` (версия, bundle ID, флаг `MAKALAM_REST_ENABLED`), `Teswirim-Info.plist` (фоновое обновление) |
| `TeswirimTests` | XCTest (запускаются и в Xcode, и через SwiftPM — 125 тестов); фикстуры — реальные анонимные ответы сайтов |
| `Tools` | `LiveCheck` (живая проверка чтения), `probe_auth.py` (проверка API с входом, запускаете вы сами), `swift-win.cmd` |

## Как устроены сайты (обновлено 22.12.2026)

**Teswirler**: REST API на NestJS (`https://api.teswirler.com`, ответы в обёртке `{"data": …}`). Проверено живыми
запросами и по официальному мобильному клиенту (`com.teswirler.teswirler`, Flutter + Dio).
- `GET /pikirler?sort=latest&take≤50&cursor=…` и `GET /blogs?sort=latest&cursor=…` дают хронологические
  ленты с курсором `(createdAt|publishedAt, id)`. Без `sort=latest` лента сортируется по лайкам.
- Тип материала определяется эндпоинтом: `/pikirler` — короткие посты (с поддержкой цитат `quoted`, репостов,
  опросов, видео, `editedAt` и галочек `isVerified`), `/blogs` — статьи (HTML в `body`).
- Авторизация: `POST /auth/login {identifier, password, returnTokens: true}` и `POST /auth/refresh` возвращают
  `accessToken` и одноразовый `refreshToken` напрямую в JSON (с сохранением cookie-совместимости).
- Нативный вход через Google: сервер поддерживает `POST /auth/google/token {idToken, returnTokens: true}`
  (реализовано в `TeswirlerClient.signInWithGoogle(idToken:)`; для UI в Xcode нужен Google OAuth Client ID).
- Мобильные возможности API: репосты (`POST|DELETE /pikirler/{id}/repost`), цитаты (`POST /pikirler` с `quotedId`),
  правка пикиров (`PATCH /pikirler/{id}`), лайки и удаление комментариев (`/pikirler/{id}/comments/{cid}/like`,
  `/blogs/comments/{cid}/like`), лёгкий `/conversations/unread-count` и `DELETE /conversations/{id}`,
  темы (`/topics`, `/blogs?topic=`, `/topics/{slug}/follow`), выделенный `/pikirler/hashtag/{tag}`,
  онлайн-пользователи (`/users/online`), закладки и лайки (`/me/saved/*`, `/me/liked/*`), списки подписчиков
  (`/users/{u}/followers|following`), личный блок/мьют/жалобы (`/users/{u}/block|mute`, `/me/relations`, `/reports`),
  push-токены (`POST|DELETE /notifications/push-token`) и модерация (`/admin/*`, `/moderation/rules`).

**Makalam**: веб-клиент работает через React Router (SSR) поверх Django. Данные страниц отдают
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
| Репосты и цитаты | ✅ `POST/DELETE /pikirler/{id}/repost`, `quoted` / `quotedId` (живьём подтверждены `isRepostedByMe`, `quoted`, `quotesCount`) | ✅ во вкладке профиля: `reposted_by`, `reposted_date`, `quote` | Меню «Репост / Цитировать» (`QuotePostSheet`), строка «↻ Имя repost etdi» и карточка цитаты |
| Видео | ✅ `images[{type: VIDEO}]`, mp4 | ⛔ в ленте не встречалось | Кадр-превью, плеер на весь экран |
| Опросы | ✅ `poll{options[{text, votesCount}], totalVotes}` + `POST .../poll/vote` | 🔎 `poll{options[{text, percent, is_winner}], total_votes, ends_at}` + `intent: vote` | Голосование по нажатию и полосы результатов |
| Цитаты, ссылки, матчи | ✅ `quoted` в `/pikirler` | ✅ `quote`, 🔎 `link_preview{url, domain, title, image}`, ✅ `match` | Компактные карточки под постом |
| Статья и комментарии | ✅ `GET /blogs/{slug}`, `GET /blogs/{id}/comments` | ✅ `{article.path}_.data` (обсуждение вложено) | Включено, нативный ридер с New York serif |
| Вход по логину и паролю | ☑️ `/auth/login` (`returnTokens: true`), `/auth/refresh`, `/auth/me` | ✅ форма и токен `/login/_.data`, 🔎 ответ action | Включено на обоих |
| Вход через Google | ✅ `POST /auth/google/token` (`idToken`) реализован в клиенте | ⛔ нет обмена кода для приложений | В клиенте Teswirler готово (UI ждёт iOS OAuth Client ID) |
| Публикация pikir | 🔎 `POST /pikirler {content, images, poll, mentionedUserIds}` | 🔎 `POST /posts/action {intent: create, key, parent: null, posts}`: тело как у `Ut()` в композере сайта | Включено на обоих* |
| Фото в pikir | 🔎 `POST /uploads?folder=teswirs`, до 4 файлов, ≤ 5 МБ | 🔎 `POST /posts/upload` (multipart `upload` → 201 `{id}`, 503 → повтор), до 6 файлов, ≤ 10 МБ | Включено на обоих |
| Ответ на пост и на ответ | 🔎 `POST /pikirler/{id}/comments` или `/blogs/{id}/comments {content, image, parentCommentId, mentionedUserIds}` (401 без входа) | 🔎 тот же `POST /posts/action`, `parent` = id поста или ответа; у статьи — id её поста | Включено на обоих |
| Фото в ответе | 🔎 одно, `image` из `/uploads?folder=teswirs` | 🔎 до 6, как в посте | Включено |
| Фото и видео в чате | 🔎 файл в `POST /uploads?folder=chat` → `url`, затем `POST …/messages {content, parentMessageId, attachmentUrl}`; один файл на сообщение, фото ≤ 5 МБ, видео ≤ 20 МБ (модуль чата сайта) | 🔎 `POST /chat-api/conversations/{id}/media` (`file`, `kind=image`) → `attachment_ids`, сообщение `kind: images`; видео нет | Включено на обоих |
| Ответ на сообщение в чате | 🔎 `parentMessageId` | 🔎 `reply_to_seq` | Включено на обоих |
| Ответы на ответы (любая глубина) | ✅ `GET /pikirler/{id}/comments/{cid}/replies?skip&take` (у статей `/blogs/…`) → `{items, hasMore}`, у ответов свой `repliesCount` | ✅ `GET /posts/list?source=replies&id={ответ}&sort=top` | «N jogaby görkez» под ответом |
| Лимит текста | ⛔ клиентского лимита нет, проверяет сервер | ✅ 500 символов (`postRules` из root-loader) | Показывается в форме |
| Проверка после потерянного ответа | 🔎 `GET /pikirler/user/{username}`, сверка текста и времени | 🔎 профиль `/@user/_.data`; повтор безопасен благодаря `key` | Реализовано |
| Список диалогов | ☑️ `GET /conversations?skip&take` | 🔎 `GET /chat-api/conversations?folder=primary/requests&cursor` (модуль API чата сайта; 403 без входа) | Включено на обоих |
| История чата | 🔎 `GET /conversations/{id}/messages?take&cursor` | 🔎 `…/messages?limit&before_seq` → `{results, has_more_before}` | Включено на обоих |
| Отправка ответа | ☑️ `POST /conversations/{id}/messages {content}` | 🔎 `POST …/messages {client_id, kind, text, reply_to_seq, attachment_ids}` + `X-Chat-User` | Включено на обоих |
| Вложения, ответы, реакции в чате | 🔎 `attachmentUrl`+`attachmentType`, `parentMessage`, `reactions` | 🔎 `attachments[{url, thumb_url}]`, `reply_to`, `reactions` | Показываются |
| Новый диалог из профиля | 🔎 `POST /conversations/with/{userId}` | 🔎 `POST /chat-api/conversations {username}` | Кнопка «Hat ýaz» |
| Прочтение моих сообщений | 🔎 `isRead` у сообщения, `participants[].lastReadAt` у диалога (`GET /conversations/{id}`) | 🔎 `peer_read_seq` у диалога (`getConversation`): прочитаны мои сообщения с `seq` ≤ этого числа | Две галочки «Okaldy» |
| Удаление своего сообщения | 🔎 `DELETE /conversations/{id}/messages/{messageId}` | 🔎 `DELETE /chat-api/conversations/{id}/messages/{seq}` | В меню сообщения, с подтверждением |
| Реакции | 🔎 `PUT …/messages/{id}/reaction {emoji}`, набор 👍❤️😂😮😢🙏 | 🔎 `POST …/messages/{seq}/reactions {emoji, on}` → `{reactions}` | Ряд в меню сообщения, нажатие на реакцию снимает её |
| «Печатает…» | ⛔ на сайте нет (в коде чата нет ни одного `typing`) | 🔎 Centrifugo `wss://makalam.com/connection/websocket`: токен `POST /chat-api/realtime/token`, канал `typing:{id}` с токеном `POST …/typing-token`, публикация `{t: 1}` | Строка в шапке чата |
| Удаление чата и непрочитанные | ✅ `DELETE /conversations/{id}`, `GET /conversations/unread-count` | 🔎 `unread_count`, `has_unread` | Свайп для удаления чата, быстрый счётчик |
| Отметка о прочтении | 🔎 `PATCH /conversations/{id}/read` | 🔎 `POST …/read {seq}` | Вызывается при открытии чата |
| Список уведомлений | ☑️ `GET /notifications?skip&take`, `GET /notifications/unread-count` | 🔎 `/notifications/page/?filter&cursor`, счётчики `unreadCount`, `chatUnread` | Локальные уведомления и экран уведомлений |
| Лайк поста и комментария | ✅ `POST/DELETE /pikirler|blogs/{id}/like`, `/pikirler/{id}/comments/{cid}/like`, `/blogs/comments/{cid}/like` | 🔎 `/posts/action {intent: like, id, value}` | ♥ под постом и комментариями |
| Репост и цитата | ✅ `POST/DELETE /pikirler/{id}/repost`, `POST /pikirler {quotedId}` | 🔎 `/posts/action {intent: repost, id, value}` | ↻ под постом (на Teswirler — меню с цитированием) |
| Закладки | ✅ `POST/DELETE /pikirler|blogs/{id}/save`, `GET /me/saved/pikirler|blogs` | 🔎 в `MakalamRESTClient`: `/api/posts/{id}/save/`, `/api/posts/saved/` | 🔖 под постом, свайп в ленте, экран «Belliklerim» |
| Голос в опросе | 🔎 `POST /pikirler/{id}/poll/vote {optionId}` | 🔎 `/posts/action {intent: vote, id, option}` | Нажатие на вариант |
| Правка своего поста | ✅ `PATCH /pikirler/{id} {content}` (`editedAt`) | 🔎 `/posts/action {intent: edit, id, content, image_alts, link_card_off}` | Меню поста (`EditPostSheet`) |
| Удаление поста и комментария | ✅ `DELETE /pikirler|blogs/{id}`, `DELETE /pikirler/{id}/comments/{cid}`, `/blogs/comments/{cid}` | 🔎 `/posts/action {intent: delete, id}` | Меню поста/комментария, с подтверждением |
| Подписка и списки | ✅ `POST/DELETE /users/{u}/follow`, `GET /users/{u}/followers|following` | 🔎 `POST /accounts/follow/` | Кнопка и кликабельные счётчики в профиле (`FollowListSheet`) |
| Поиск, темы и онлайн | ✅ `/search/users|pikirler|blogs|topics`, `/topics`, `/blogs?topic=`, `/users/online` | ✅ `/search/` → `/social/page?source=search` | Вкладка «Gözleg» (`.searchable`, «Häzir onlaýn», «Mowzuklar») |
| Страница тега | ✅ `GET /pikirler/hashtag/{tag}?skip&take` | ✅ `/tags/{tag}/` → `/social/page?source=tag` | По нажатию на #тег |
| Безопасность и жалобы | ✅ `POST/DELETE /users/{u}/block|mute`, `GET /me/relations`, `POST /reports` | ⛔ | Меню профиля/поста/комментария (`ReportSheet`) |
| Модерация (MODERATOR/ADMIN) | ✅ `/moderation/rules`, `/admin/*` (скрыть/восстановить/удалить/рекомендовать/блок) | ⛔ | Автоматически видна для ролей модератора/админа |
| Заявки на переписку | ⛔ | 🔎 `folder=requests`, `POST …/accept`, `…/decline` | Плашка в чате |
| Новый диалог | 🔎 `/search/users` + `POST /conversations/with/{userId}` | 🔎 `GET /chat-api/people?q` + `POST /chat-api/conversations {username}` | Кнопка в «Hatlar» |
| Голосовые сообщения | ⛔ | 🔎 вложение `kind: voice`, `duration_ms` | Проигрыватель в пузыре |
| Мгновенные сообщения | ⛔ в официальном клиенте тоже polling (`PollingController`), в приложении опрос раз в 5 с | 🔎 Centrifugo, личный канал `chat:user#{id}` | Чат Makalam обновляется сразу, опрос раз в 20 с |
| Страница уведомлений | ☑️ `GET /notifications?skip&take`, `PATCH /notifications/{id}/read`, `/read-all` | 🔎 загрузчик `/notifications/`, `POST /notifications/act/` | Колокольчик в шапке лент + свайп «Прочитано» |
| Push на устройство | ✅ `POST|DELETE /notifications/push-token {token, platform}` реализованы в клиенте (нужен APNs/FCM мост на сервере и capability в Xcode) | ⛔ только Web Push для браузера (`/notifications/push/`, VAPID) | Пока работают локальные уведомления из фоновых проверок |

\* Публикация в Teswirler использует тот же REST API и тот же токен, что и подтверждённые ботом эндпоинты.
Сам вызов `POST /pikirler` с тестовым аккаунтом ещё не выполнялся, см. «Что осталось проверить».

**Чаты Makalam** раньше были выключены как непроверенные, поэтому в приложении вместо списка была заглушка.
Теперь они работают через API чата самого сайта. Эндпоинты и поля взяты из его модуля `api-*.js`:
`listConversations`, `listMessages`, `sendMessage`, `markRead`, `createConversation`. Записи сайт привязывает к
пользователю заголовком `X-Chat-User` с числовым id. Веб-клиент берёт этот id из `sub` токена
`POST /chat-api/realtime/token`, приложение делает так же. На ответ 409 `user_mismatch` приложение показывает
понятную ошибку и запрашивает новый токен. С аккаунтом это ещё не проверялось.

**Публикация, ответы и фото в Makalam** включены, DEBUG-переключатель убран. Тело запроса совпадает с тем, что
собирает композер сайта: функция `Ut(parent, posts, quote)` в его app shell, вызов
`Ut(c?.id ?? null, f, l?.id ?? null)`. Фото загружаются, как у сайта:
`POST /posts/upload` (поле `upload`, до 5 попыток на 503). Создание — `POST /posts/action` (до 3 попыток на 409
с тем же `key`). Сайт отправляет оба запроса как обычный `fetch` с cookie, без CSRF-заголовка. Сессия считается
потерянной при 401 или 403 без `code`, как у сайта. Маршруты есть (GET → 400), но с аккаунтом они ещё не
вызывались.

### Каких серверных интерфейсов не хватает

**Makalam**
1. Публичный API с токенами вместо cookie+CSRF-маршрутов веб-приложения: вход, `GET /me`, создание поста,
   загрузка фото, чаты.
2. Хронологическая анонимная лента (`source=latest`) и отдельный список статей с курсором.
   Без этого склейка с Teswirler не может гарантировать порядок для постов Makalam (см. ниже).
3. Вход через Google для нативных клиентов: OAuth с PKCE и redirect на custom scheme / universal link
   с одноразовым кодом, который приложение обменивает на токены.

**Teswirler**
1. Идемпотентность `POST /pikirler` и `POST /conversations/{id}/messages` (заголовок `Idempotency-Key` или
   поле `clientId`). Сейчас после потерянного ответа приложение ищет пост в профиле, а для сообщения
   перечитывает историю. Без ключа повтор может создать дубль, поэтому автоматически он не делается.
2. Опубликованное ограничение длины pikir, например в ответе `/auth/me` или в конфиге.
3. iOS OAuth Client ID для уже существующего `POST /auth/google/token` и серверный APNs/FCM мост для уже
   существующего `POST /notifications/push-token`.

**Оба сайта: настоящие push-уведомления.** Сейчас ни один сайт не умеет отправлять push в iOS-приложение.
Нужны:
- эндпоинт регистрации устройства, например `POST /devices {apnsToken, platform: "ios", bundleId}` и `DELETE` при выходе;
- отправка через APNs с ключом `.p8` аккаунта разработчика (team ID, key ID), на тех же событиях, что уже
  создают уведомления на сайте. У Makalam это `/notifications/push/` для Web Push, у Teswirler — `/notifications`;
- в приложении — capability Push Notifications и `registerForRemoteNotifications`.

После этого локальные проверки можно оставить как запасной путь.

## REST API Makalam

Добавлен альтернативный клиент `MakalamRESTClient` для `/api/*` с Bearer-авторизацией, идентификатором
устройства и отдельной сессией в Keychain. 17 декабря 2026 года REST-лента и статьи возвращали HTTP 403 для
Teswirim, поэтому в обычных сборках выбран действующий веб-клиент. Для тестовой сборки с одобренным доступом
можно установить `MAKALAM_REST_ENABLED = YES` в локальной конфигурации Xcode. Анонимная проверка выполняется
командой `Tools\swift-win.cmd run --build-system native LiveCheck --makalam-rest`.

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
  - **независимые запросы идут одновременно.** У Teswirler это пост и его ответы, статья и её первые
    комментарии, профиль и его первые посты, три запроса проверки уведомлений. У Makalam — обе папки чатов
    и токен чата для первой отправки. Замер с этой машины: пост Teswirler с ответами открывается за 1,34 с
    вместо 3,13 с (медиана из трёх);
  - лента Teswirler берёт 40 постов за запрос вместо 20: сервер отвечает на 50 так же быстро, как на 20
    (замер), а склейке нужно меньше обращений;
  - загрузчики поста, статьи и профиля Makalam вызываются с `_routes=<маршрут>`, как это делает клиент самого
    сайта: корневой загрузчик (пользователь, счётчики, правила, тренды) не выполняется и не передаётся;
  - одинаковые GET-запросы, запущенные одновременно (экран, проверка уведомлений, список чатов), делят один
    сетевой вызов (`InFlightRequests`); токен чата Makalam запрашивается один раз;
  - сразу после запуска обе ленты стартуют вместе, а при входе грузятся и чаты, так что вкладки открываются
    с готовым содержимым;
  - статья, на которой лента задержалась 0,7 с, загружается заранее (не больше двух одновременно, хранится
    5 минут), и экран статьи открывается без ожидания.
- **Профили.** Нажатие на аватар, имя, @упоминание, автора репоста или ссылку вида `makalam.com/@user` /
  `teswirler.com/@user` открывает профиль на сайте этого автора. В профиле есть обложка, аватар, описание,
  счётчики, вкладки с бесконечной прокруткой, «Hat ýaz» (если у этого сайта есть вход и чат) и «Saýtda aç».
  У закрытых профилей Makalam показывается замок.
- **Медиа.** Раньше видео Teswirler (mp4 в `images` с `type: VIDEO`) отбрасывались при разборе. Теперь у видео
  кадр-превью (`AVAssetImageGenerator`) и плеер на весь экран. Фото открываются в просмотрщике: листание,
  масштабирование щипком и двойным касанием. Для плиток в ленте Makalam берётся уменьшенная версия
  (`small.url`), а одиночное фото сохраняет свои пропорции. Под постом показываются опросы, цитаты, карточки
  ссылок и футбольные матчи.
- **Ответы.** Внизу поста и статьи есть строка ответа. На кнопке и в подсказке указан сайт поста, ответ уходит
  только туда. «Jogap ber» под ответом делает его родителем: в Teswirler это `parentCommentId`, в Makalam ответ
  на ответ становится постом с этим `parent`. Есть фото (Teswirler — одно, Makalam — до 6) и счётчик лимита
  500 знаков у Makalam. Двойное нажатие блокируется. При ошибке текст остаётся. Если ответ сервера потерян,
  ответы перечитываются: у Makalam повтор с тем же `key` безопасен, у Teswirler ключ новый.
- **Ссылки.** В тексте постов, ответов и сообщений ссылки подчёркнуты. В своих пузырях чата они окрашены
  цветом текста пузыря: раньше они красились цветом акцента и сливались с фоном. Ссылки на профили, посты и
  статьи обоих сайтов (`/@user`, `/@user/post/{id}`, `/{slug}-{id}/`, `/pikirler/{id}`, `/{slug}`) открываются
  внутри приложения (`SiteLink`). Остальные открываются во встроенном браузере (`SFSafariViewController`),
  почта и телефон — системой. Если пост по ссылке не загрузился, есть «Brauzerde aç». В чате Makalam под
  сообщением показываются карточки ссылок (`link_cards`) и пересланные посты (`post`), их присылает сам сайт.
- **Страница уведомлений.** Колокольчик в шапке Pikirler и Makalalar показывает число непрочитанных и открывает
  общий список уведомлений обоих сайтов, от новых к старым, с фильтром «Hemmesi / Makalam / Teswirler». В строке:
  аватар того, кто действовал, значок вида (лайк, ответ, подписка, упоминание, репост, цитата, сообщение, опрос,
  объявление), метка сайта, время и фрагмент поста. Непрочитанные выделены. Типы двух сайтов (`LIKE`, `new_like`…)
  сведены в одни категории. Нажатие отмечает уведомление прочитанным на его сайте и открывает пост, статью,
  профиль или чат внутри приложения. Есть «Hemmesini okaldy et». Каждый сайт листается сам по себе, а сайт без
  входа показывает свою кнопку входа. Локальное уведомление о лайке или ответе тоже открывает эту страницу.
  Makalam теперь отдаёт в проверку уведомлений не только счётчик, но и сами уведомления, поэтому оповещение
  говорит, что именно случилось.
- **Обновление сессии Teswirler.** Refresh-токены сервера одноразовые. Когда несколько запросов
  одновременно получали 401 с истёкшим access-токеном (уведомления, чаты, экран), каждый вызывал `/auth/refresh`.
  Первый вызов менял токен, остальные приходили со старым, получали 401, и приложение стирало сессию: «выходит само».
  Теперь всегда идёт только одно обновление, остальные запросы его ждут. Если токен уже обновил другой запрос,
  повтор идёт без обновления. Клиент пробует обновить токен за минуту до `exp` из JWT. При сетевом сбое
  сохранённая сессия остаётся, и текущий запрос больше не отправляет тот же refresh-токен. Автоматический
  выход срабатывает при ответе `/auth/refresh` с HTTP 401 и `statusCode: 401` в JSON. Ошибка воспроизведена тестом
  `SessionRefreshTests` с поддельным сервером, который меняет токен при каждом обновлении. На старой логике:
  5 обновлений, 4 отклонены, выход из аккаунта. На новой: одно обновление, вход сохраняется.
- **Время и прочтение в чате.** Время без часового пояса (так его иногда отдаёт Teswirler, и бот поэтому считает
  его UTC) раньше не разбиралось: у сообщения пропадало время, и оно уезжало в конец. Теперь такие строки, время
  через пробел и Unix-время читаются как UTC и показываются в 24-часовом формате по часовому поясу телефона.
  Сообщения упорядочены по времени, затем по `seq`. Прочтение: одна галочка — отправлено, две в цвете акцента —
  прочитано. Источник для Teswirler — `isRead` и `lastReadAt` собеседника, для Makalam — `peer_read_seq`. Прочитанное
  не возвращается в «отправлено». Открытый чат обновляется каждые 5 секунд (у сайтов нет канала реального
  времени для приложения), и новые входящие сразу отмечаются прочитанными на сайте.
- **Действия с постами и комментариями.** Под постом есть ♥, ↻ (на Teswirler — меню «Репост / Цитировать» с
  `QuotePostSheet`) и 🔖 (плюс свайп для закладок в ленте и экран «Belliklerim» в меню аккаунтов). Действие
  показывается сразу, ответ сайта его уточняет, при отказе откатывается с сообщением. Состояние одно для всех
  экранов (`PostActions`): лайк в ленте виден и в посте, и в профиле. Поддерживаются правка (`EditPostSheet`) и
  удаление своих постов на обоих сайтах, лайки и удаление своих комментариев на Teswirler, жалобы (`ReportSheet`),
  личный блок/мьют, верифицированные галочки (`VerifiedBadge`), метка «Üýtgedilen» и модераторские меню Teswirler.
  В профиле есть кнопка подписки и кликабельные счётчики подписчиков/подписок (`FollowListSheet`). Без входа любое
  действие предлагает войти на сайт этого поста.
- **Поиск, темы и теги.** Отдельная вкладка **Gözleg** использует нативный `.searchable` + `.searchScopes` для
  поиска по обоим сайтам сразу (люди, посты, статьи) с фильтром по сайту. Пока запрос пуст, показывается лента
  «Häzir onlaýn» (`OnlineUsersStrip`) и сетка тем «Mowzuklar» (`TopicsSection` → `TopicScreen` с подпиской на тему).
  #теги в текстах и ссылки `makalam.com/tags/…` и `teswirler.com/hashtag/…` открывают страницу тега с постами обоих сайтов.
- **Чат: заявки, новый диалог, голосовые, мгновенные сообщения.** Заявки Makalam помечены «Haýyş», в чате есть
  «Kabul et / Ret et». Кнопка ✎ в «Hatlar» ищет людей на выбранном сайте и открывает диалог. Голосовые сообщения
  Makalam проигрываются в пузыре. Открытый чат Makalam подписан на личный канал реального времени и обновляется
  сразу при новом сообщении, прочтении или реакции. Опрос остаётся страховкой и идёт раз в 20 секунд. У Teswirler
  реальное время — socket.io, его в приложении нет, там опрос раз в 5 секунд.
- **Push.** У Teswirler есть `POST /notifications/push-token`, но его веб-клиент передаёт только веб-push браузера
  (`platform: "WEB"`). Чтобы уведомления приходили в iOS-приложение мгновенно, сервер Teswirler должен принимать
  токен APNs и отправлять через Apple с ключом приложения. Это работа на стороне владельцев сайта. Makalam
  тоже поддерживает только веб-push. Пока работают локальные уведомления из фоновых проверок.
- **Исправлено:** Teswirler отмечает прочтение уведомлений и чатов методом `PATCH`, а приложение раньше слало
  `POST`.
- **Действия в чате.** В меню сообщения (долгое нажатие) есть ряд быстрых реакций, «Jogap ber», «Göçür» и для своих
  сообщений «Poz» с подтверждением. Реакция ставится сразу, а потом заменяется ответом сайта. При ошибке она
  откатывается с сообщением. Нажатие на свою реакцию под пузырём снимает её. «…ýazýar» есть только у Makalam:
  приложение подключается к его серверу реального времени (Centrifugo) тем же способом, что и сайт. Собеседник видит,
  что вы печатаете (сигнал не чаще раза в 3 секунды), а вы видите его набор в шапке чата 6 секунд после сигнала.
  Свои сигналы отсекаются по id пользователя из токена. У Teswirler такой функции на сайте нет.
- **Ветки ответов.** Раньше показывался только первый уровень ответов. Теперь под ответом, у которого есть свои
  ответы, стоит «N jogaby görkez». Ветка раскрывается на месте и вкладывается на любую глубину (отступ растёт до
  4 уровней), есть «Ýene jogaplar». Свой ответ на вложенный ответ появляется сразу под ним.
- **Фото и видео в чате Teswirler.** Раньше отправить их было нельзя. Теперь — одно фото или видео на сообщение,
  как на сайте: файл уходит в `/uploads?folder=chat`, сообщение — с `attachmentUrl`. Размер проверяется до
  отправки (видео до 20 МБ). Ответ на сообщение передаётся через `parentMessageId`.
- **Фото и ответы в чате Makalam.** Кнопка фото (до 6), превью с удалением, «Jogap ber» в меню сообщения
  (`reply_to_seq`). Пока идёт отправка, показывается пузырь с числом фото. При ошибке «Gaýtala» отправляет те
  же фото и ту же цитату с тем же `client_id`.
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

## Проверки, которые реально выполнены (Windows 11, Swift 6.4, обновлено 22.12.2026)

| Проверка | Как | Результат |
| --- | --- | --- |
| Анонимные API обоих сайтов | Живые запросы + разбор клиентов сайтов | Эндпоинты и поля из таблицы выше |
| Синтаксис всех SwiftUI/App/Platform файлов | `swiftc -parse` | OK (0 ошибок) |
| Сборка ядра | `swift build --build-system native` | OK |
| Unit-тесты | `Tools\swift-win.cmd test --build-system native` | **119/119 пройдено** (0 предупреждений) |
| — новые функции Teswirler | `TeswirlerNewFeaturesTests`: репосты, цитаты (`quotedId`), `PATCH /pikirler/{id}`, лайки/удаление комментариев по раздельным маршрутам, `/conversations/unread-count`, `DELETE /conversations/{id}`, темы, онлайн, закладки, блок/мьют/жалобы, `/auth/google/token`, `/notifications/push-token`, `isVerified`, `editedAt` | ✅ |
| — модерация и роутинг уведомлений | `ModerationTests`, `NotificationTapTests`, `MakalamRESTClientTests`, `SessionRefreshTests` | ✅ |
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
| Время открытия (живой замер, `LiveCheck`) | Пост Teswirler с ответами 1,1–1,6 с, пост Makalam 0,9–1,1 с, статья Teswirler с комментариями 0,4–0,7 с, профиль Teswirler с постами 0,4–0,5 с, профиль Makalam 0,9–1,6 с | ✅ |
| — ответы и фото | `ReplyTests`: тело `posts/action` совпадает с композером сайта (числовой `parent`, `images[{image, alt}]`, `key`), тело сообщения чата с `kind: images` и `reply_to_seq`, ответ уходит только на сайт поста, лимиты текста и фото проверяются до отправки, фото и цитаты идут отдельным вызовом | ✅ |
| — разбор реальных ответов | `ParsingTests` на сохранённых фикстурах обоих сайтов | ✅ |
| Живые запросы через клиенты приложения | `LiveCheck` | **Все проверки пройдены**: по 20 постов на странице у каждого сайта; страница 2 без пересечений; пост с ответами; статьи с разбором HTML (45 и 29 блоков); склеенная лента из 119 постов (Makalam 39, Teswirler 80) отсортирована и без дублей; запись без сессии отклоняется локально, а маршруты Makalam выключены. Повтор после изменений: первые строки Pikirler за 1,2 с, Makalalar за 0,4 с (20 строк; раньше статьи ждали Makalam); за 4 догрузки 123 строки, 11 поздних постов Makalam ждут за плашкой; уведомления без входа не запрашиваются |
| Задержки сайтов | `curl -w` по 3 раза | `makalam.com/_.data` 1,0–1,8 с, `api.teswirler.com/pikirler` 1,2–3,3 с, следующие страницы Makalam 1,3–2,2 с; страница 2 Makalam содержит посты новее страницы 1 |

Вход и запись под аккаунтом не выполнялись. Тестовых аккаунтов в этой сессии не было, а входить
под личными аккаунтами в production я не стал.

## Что осталось проверить на macOS

1. Сборка в Xcode и запуск в симуляторе. SwiftUI-слой (`Teswirim/UI`, `App`, `Platform`) на Windows проверен
   только синтаксически: типы SwiftUI и UIKit не проверялись.
2. `xcodebuild … test`: те же 125 тестов внутри app-хоста (запускаются автоматически в GitHub Actions).
3. В симуляторе вручную:
   - пролистать Pikirler до 5+ страниц, переключая фильтры и вкладки; позиция и путь должны сохраниться;
   - выключить сеть, обновить ленту, включить и нажать «Gaýtala» у одного источника;
   - открыть пост и статью обоих сайтов, проверить ссылки, картинки и «Paýlaş» (каноническая ссылка);
   - в модальном экране публикации (`ComposeScreen`) начать текст для Makalam и Teswirler, перезапустить приложение: черновики должны остаться;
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
5. С **тестовым** аккаунтом Makalam:
   - вход в приложении: неверный пароль → «Giriş başartmady»; верный → аккаунт в «Hasaplar», после перезапуска
     сессия сохраняется; выход;
   - пост с 1–6 фото из «Ýaz», ответ на пост, ответ на ответ и ответ под статьёй, каждый с фото. Проверить на
     сайте, что всё на месте, а «ответ на ответ» висит под нужным ответом;
   - чат: отправка фото, ответ на сообщение, «Gaýtala» после отключения сети.
   Если что-то не сработает, сохранить текст ошибки: приложение показывает `detail` из ответа сайта.
6. Доступность и визуальная проверка: VoiceOver на карточках, Dynamic Type (вплоть до AX3), Dark Mode, Increase Contrast, компактные карточки ленты (`PostRow`/`ArticleRow`), New York serif в `Makalalar`, экран закладок «Belliklerim» и обзор «Häzir onlaýn» / «Mowzuklar» во вкладке «Gözleg».

## Безопасность локальных файлов

`data.txt` в корне проекта содержит логины и пароли. Файл внесён в `.gitignore` и не входит в Xcode-таргеты,
но его лучше удалить и сменить эти пароли: они были переданы открытым текстом. Для проверок нужны отдельные
тестовые аккаунты.
