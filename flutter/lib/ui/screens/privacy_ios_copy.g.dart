// Generated from docs/ios/privacy.md. Edit the policy Markdown file.
// dart format off
import 'privacy_copy.g.dart' show PrivacySection;

const privacyIosRU = <PrivacySection>[
  (
    title: "Политика конфиденциальности MAXIM для iOS",
    paragraphs: [
      "MAXIM — независимое приложение для общения через MAX. Для переписки с близкими и звонков вы используете свой аккаунт MAX. Отдельный аккаунт в MAXIM создавать не нужно.",
      "MAXIM передаёт данные для общения в MAX и его службы доставки файлов и звонков. Приложение не отправляет копию переписки или адресной книги на отдельный сервер разработчика MAXIM. В приложении нет рекламных модулей. О том, как сервис обрабатывает и хранит данные, читайте в политике конфиденциальности MAX.",
      "По вопросам конфиденциальности и удаления данных пишите на support@darkmsg.ru.",
    ],
    links: <String, String>{"политике конфиденциальности MAX": "https://legal.max.ru/pp", "support@darkmsg.ru": "mailto:support@darkmsg.ru"},
  ),
  (
    title: "Учебный профиль",
    paragraphs: [
      "На экране входа выберите «Как пользоваться MAXIM» → «Открыть учебный профиль». Номер телефона не нужен. Чаты и контакты вымышлены. MAXIM не отправляет учебные сообщения, выбранные файлы и голосовые записи в MAX. Для записи голоса нужен доступ к микрофону.",
      "Когда вы закрываете учебный профиль, приложение сбрасывает его настройки, переписку и временные пароли Dark Message. Исходные файлы остаются у вас. Временные копии файлов и записей могут оставаться в кеше до его очистки. Для практики выбирайте примеры без личных данных.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Вход в MAX и настройки профиля",
    paragraphs: [
      "Приложение предлагает телефонный код страны по региону устройства. Для этого не нужен доступ к геолокации. По нажатию «Вставить» MAXIM читает текст из буфера обмена.",
      "В зависимости от способа входа MAX получает номер телефона, код подтверждения, пароль для входа, данные запроса по QR-коду или токен сеанса. Токен позволяет продолжить работу без повторного ввода кода. Если вы меняете имя, фамилию, почту для восстановления, список заблокированных пользователей или настройки безопасности, MAX получает соответствующие данные и коды подтверждения.",
      "При подключении MAX получает случайный идентификатор установки, тип сеанса, язык и версию клиента из параметров подключения. При восстановлении старых мобильных сеансов приложение также может передать модель устройства, версию iOS, архитектуру процессора, разрешение экрана и часовой пояс. Принимающие серверы видят IP-адрес подключения.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Поиск и импорт контактов",
    paragraphs: [
      "Поиск в MAX доступен без доступа к телефонной книге. При вводе MAXIM ищет среди чатов и контактов, полученных из вашего аккаунта и сохранённых на устройстве. Когда вы запускаете поиск в MAX, сервис получает введённое имя или номер. В результатах видны профили, доступные вашему аккаунту. При подтверждении добавления человека MAX получает идентификатор выбранного профиля. Если вы создаёте контакт в MAX вручную, сервис получает введённые имя, фамилию и номер.",
      "С вашего разрешения MAXIM может искать людей по имени или номеру в контактах iOS. При выборе контакта приложение подставляет его номер в строку поиска. Имя из адресной книги остаётся на устройстве.",
      "Импорт требует отдельного подтверждения. MAXIM читает доступные записи адресной книги и убирает повторяющиеся номера. За один импорт приложение отправляет в MAX до 50 номеров по одному, без имён. Найденные профили сохраняются на устройстве.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Переписка, файлы и звонки",
    paragraphs: [
      "Чаты. MAXIM получает из MAX сведения о чатах, участниках, сообщениях и вложениях. Для доставки приложение передаёт сервису идентификаторы чатов и участников, текст и выбранные вложения. Их получают участники беседы. Если включён индикатор набора, MAX получает сигнал о том, что вы печатаете. Текста черновика в этом сигнале нет.",
      "Фото, видео и звук. Вы выбираете, какие фото, видео и документы отправить. Приложение использует камеру для съёмки, видеозвонков и чтения QR-кодов, микрофон — для голосовых сообщений, звонков и записи звука при съёмке. Службы доставки файлов получают вложения и сведения о них, например имя файла, формат и размер.",
      "Расшифровка записей. Если вы запрашиваете текст обычного голосового или видеосообщения, MAXIM передаёт в MAX идентификаторы записи, сообщения и чата. Полученный текст сохраняется на устройстве.",
      "Звонки. Для исходящего звонка или проверки модуля связи приложение загружает компоненты с web.max.ru. Для соединения со службами звонков MAX использует данные сеанса, идентификаторы участников и параметры подключения. Собеседник слышит ваш голос и видит видео, если камера включена. Проверка доступа не вызывает собеседника.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Dark Message и QR-коды",
    paragraphs: [
      "Основное соединение с MAX защищено протоколом TLS. Приложение передаёт файлы через HTTPS. MAX может обрабатывать содержимое обычных сообщений и вложений.",
      "Если вы включите Dark Message в чате, приложение зашифрует на устройстве новые тексты и вложения перед отправкой и отключит индикатор набора. MAX получит зашифрованное содержимое и данные для доставки, включая идентификаторы чата и сообщения. Режим не распространяется на звонки и ранее отправленные обычные сообщения.",
      "Если вы выбрали «Запомнить на этом устройстве», любой, кто откроет разблокированное приложение, сможет прочитать защищённые сообщения. Чтобы удалить сохранённый пароль чата, откройте Dark Message и нажмите «Заблокировать». Для чтения снова понадобится пароль.",
      "MAXIM распознаёт QR-коды на устройстве. При подтверждении входа на другом устройстве приложение отправляет запрос в MAX. Если вы делитесь QR-кодом с зашифрованным паролем чата, выбранное приложение получает изображение без PIN-кода. Получатель может сохранить копию. Передайте PIN-код отдельно.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Хранение и удаление данных",
    paragraphs: [
      "На устройстве. В отдельной базе каждого профиля хранятся чаты, сообщения, контакты, данные о вложениях, до 100 последних исходящих звонков и очередь отправки. При восстановлении связи MAXIM может повторить отправку. У истории сообщений нет установленного срока автоматической очистки. Временные файлы могут оставаться в кеше, пока их не удалит приложение или система.",
      "Связка ключей iOS. В ней приложение хранит данные для повторного входа, идентификатор установки, параметры защиты чатов и, по вашему выбору, пароли Dark Message. База переписки хранится отдельно от связки ключей.",
      "Разрешения. В настройках устройства откройте «Конфиденциальность и безопасность» и выберите нужную категорию, например «Контакты» или «Микрофон». Отзыв разрешения ограничивает дальнейший доступ и не удаляет ранее отправленные данные.",
      "Очистка истории. В информации о чате нажмите «Очистить историю». MAXIM удалит записи о сообщениях и вложениях этого чата из локальной базы. Сообщения могут снова загрузиться из MAX. Историю звонков можно очистить отдельно в меню вкладки «Звонки».",
      "Выход и удаление приложения. В MAXIM выберите «Настройки» → «Выйти из аккаунта». При успешном выходе MAXIM всегда удаляет данные входа и сохранённые черновики текущего профиля. По умолчанию удаляются и запомненные пароли Dark Message, в том числе для чатов с временно выключенным шифрованием.",
      "Чтобы сохранить эти пароли, при выходе отметьте «Оставить пароли Dark Message на этом устройстве». Каждый раз флажок изначально снят. Пароли будут доступны после подтверждения входа в тот же аккаунт в этой копии MAXIM. Для переустановки нужна отдельная копия паролей. Если сеанс истёк или отозван, MAXIM удаляет запомненные пароли автоматически. Локальная история, контакты, параметры защиты чатов, другие профили и идентификатор установки остаются на устройстве.",
      "Перед удалением MAXIM убедитесь, что сможете снова войти в MAX и помните пароли чатов. Выйдите из каждого профиля, оставив флажок сохранения паролей снятым. Чтобы удалить приложение с его локальными документами и базами, выберите в iOS «Удалить приложение». При сгрузке приложения документы сохраняются. Отдельные записи в связке ключей и переданные другим приложениям копии могут сохраниться и после удаления.",
      "В сервисе MAX. Выход из MAXIM и удаление приложения не закрывают аккаунт MAX. Для удаления профиля воспользуйтесь инструкцией MAX. Сроки хранения данных на серверах определяет MAX согласно своей политике.",
    ],
    links: <String, String>{"инструкцией MAX": "https://help.max.ru/help/account/dostup_k_prophilyu/kak_udalit_svoi_prophil_v_max"},
  ),
  (
    title: "Письма в поддержку",
    paragraphs: [
      "Если вы пишете в поддержку, разработчик MAXIM получает ваш обратный адрес, текст письма и вложения, чтобы разобраться в вопросе и ответить. Письма и вложения хранятся в почтовом ящике поддержки бессрочно.",
      "Чтобы узнать, какие данные о вас есть у разработчика, исправить их или попросить об удалении, напишите на support@darkmsg.ru. Укажите, к какому обращению относится запрос. Не присылайте пароли, токены, коды подтверждения, QR-коды доступа или личную переписку.",
    ],
    links: <String, String>{"support@darkmsg.ru": "mailto:support@darkmsg.ru"},
  ),
];

const privacyIosEN = <PrivacySection>[
  (
    title: "MAXIM for iOS Privacy Policy",
    paragraphs: [
      "MAXIM is an independent app for staying in touch through MAX. To message your family and friends or make calls, you use your existing MAX account. You do not need a separate MAXIM account.",
      "MAXIM sends data to MAX and its file delivery and calling services. The app does not send a copy of your conversations or address book to a separate server run by the MAXIM developer. It contains no advertising modules. The MAX Privacy Policy explains how the service processes and stores data.",
      "For privacy questions and deletion requests, email support@darkmsg.ru.",
    ],
    links: <String, String>{"MAX Privacy Policy": "https://legal.max.ru/pp", "support@darkmsg.ru": "mailto:support@darkmsg.ru"},
  ),
  (
    title: "Practice profile",
    paragraphs: [
      "On the sign-in screen, choose “How to use MAXIM” → “Open practice profile”. You do not need a phone number. The chats and contacts are fictional. MAXIM does not send practice messages, selected files or voice recordings to MAX. Recording your voice requires microphone access.",
      "When you close the practice profile, the app resets its settings, conversations and temporary Dark Message passwords. Your original files stay where they are. Temporary copies of files and recordings may remain in the cache until it is cleared. Use examples without personal information.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Signing in to MAX and managing your profile",
    paragraphs: [
      "MAXIM suggests a calling code based on your device region. This does not require location access. When you tap “Paste”, MAXIM reads text from the clipboard.",
      "Depending on how you sign in, MAX receives your phone number, verification code, sign-in password, QR sign-in request details or session token. A token lets you keep using the app without entering a code again. If you change your name, recovery email address, block list or security settings, MAX receives the corresponding details and verification codes.",
      "When you connect, MAX receives a randomly generated installation ID, the session type, and the language and client version specified in the connection settings. When restoring older mobile sessions, the app may also send the device model, iOS version, processor architecture, screen resolution and time zone. The receiving servers can see your IP address.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Contact search and import",
    paragraphs: [
      "You can search MAX without granting access to your address book. As you type, MAXIM checks chats and contacts from your account and those stored on this device. When you run a search on MAX, the service receives the name or number you entered. Results include profiles available to your account. When you confirm adding someone, MAX receives the selected profile ID. If you create a MAX contact manually, the service receives the first name, last name and phone number you enter.",
      "With your permission, MAXIM can look up names and numbers in your iOS contacts. Selecting a contact fills in the search field with their number. The name from your address book stays on your device.",
      "Import requires separate confirmation. MAXIM reads the available address book entries and removes duplicate numbers. Each import sends up to 50 phone numbers to MAX, one at a time, without names. MAXIM saves matching profiles on your device.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Messages, files and calls",
    paragraphs: [
      "Chats. MAXIM receives chats, participant details, messages and attachments from MAX. For delivery, the app sends MAX chat and participant IDs, message text and the attachments you select. Chat participants receive what you send. If the typing indicator is enabled, MAX receives a signal when you type. This signal contains no draft text.",
      "Photos, video and audio. You choose which photos, videos and documents to send. The app uses the camera to take photos, record video, make video calls and scan QR codes. It uses the microphone for voice messages, calls and sound when recording video. File delivery services receive attachments and details such as file name, format and size.",
      "Transcription. If you request a transcript of a regular voice or video message, MAXIM sends MAX the recording, message and chat IDs. The app saves the transcript on your device.",
      "Calls. When you start an outgoing call or run a call module check, the app loads components from web.max.ru. MAX calling services use session details, participant IDs and connection settings. The other person receives your audio and, when the camera is on, your video. Checking access does not call anyone.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Dark Message and QR codes",
    paragraphs: [
      "The main connection to MAX uses TLS. The app transfers files over HTTPS. MAX can process the content of regular messages and attachments.",
      "When you enable Dark Message in a chat, the app encrypts new text and attachments on your device before sending them and turns off the typing indicator. MAX receives the encrypted content and delivery details, including chat and message IDs. This mode does not cover calls or earlier regular messages.",
      "If you select “Remember on this device”, anyone who opens the unlocked app can read protected messages. To remove a saved chat password, open Dark Message and tap “Lock”. You will need the password again to read those messages.",
      "MAXIM reads QR codes on your device. If you approve a sign-in on another device, the app sends a request to MAX. When you share a QR code containing an encrypted chat password, the app you select receives the image without the PIN. The recipient can save a copy. Share the PIN separately.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Storage and deletion",
    paragraphs: [
      "On your device. A separate database for each profile holds chats, messages, contacts, attachment details, up to 100 recent outgoing calls and a queue of messages awaiting delivery. MAXIM may retry sending queued messages when you reconnect. Message history has no automatic expiry period. Temporary files may stay in the cache until the app or the system removes them.",
      "iOS Keychain. MAXIM uses the Keychain to store sign-in details, the installation ID, chat protection settings and, if you choose, Dark Message passwords. The message database is stored separately from the Keychain.",
      "Permissions. In your device settings, open “Privacy & Security” and select a category such as “Contacts” or “Microphone”. Revoking permission limits future access and does not erase data already sent.",
      "Clearing history. Open the chat details and tap “Clear history”. MAXIM removes message and attachment records for that chat from its local database. Messages may reappear when the app loads history from MAX. You can clear the call history separately from the menu in the “Calls” tab.",
      "Signing out and deleting the app. In MAXIM, select “Settings” → “Sign out”. When you sign out successfully, MAXIM always removes the current profile’s sign-in details and saved drafts. By default, it also removes remembered Dark Message passwords, including those for chats where encryption is paused.",
      "To keep these passwords, select “Keep Dark Message passwords on this device” when signing out. The box starts unchecked each time. You can use the passwords again after verifying your identity for the same account in this installation of MAXIM. Keep a separate copy before reinstalling the app. If your session expires or is revoked, MAXIM automatically removes remembered passwords. Local history, contacts, chat protection settings, other profiles and the installation ID remain on your device.",
      "Before deleting MAXIM, make sure you can sign back in to MAX and know your chat passwords. Sign out of each profile and leave the option to keep passwords unchecked. To remove the app and its local documents and databases, choose “Delete App” in iOS. Offloading the app keeps its documents. Some Keychain entries and copies shared with other apps may remain after deletion.",
      "On MAX. Signing out of MAXIM or deleting the app does not close your MAX account. To delete your profile, follow the MAX instructions. MAX sets its server retention periods under its own policy.",
    ],
    links: <String, String>{"MAX instructions": "https://help.max.ru/help/account/dostup_k_prophilyu/kak_udalit_svoi_prophil_v_max"},
  ),
  (
    title: "Support email",
    paragraphs: [
      "If you email support, the MAXIM developer receives your return address, message and attachments to investigate your question and reply. Support emails and attachments are kept indefinitely in the support mailbox.",
      "To ask what information the developer holds about you, correct it or request deletion, email support@darkmsg.ru. Mention which support request you mean. Do not send passwords, tokens, verification codes, access QR codes or private conversations.",
    ],
    links: <String, String>{"support@darkmsg.ru": "mailto:support@darkmsg.ru"},
  ),
];

// dart format on
