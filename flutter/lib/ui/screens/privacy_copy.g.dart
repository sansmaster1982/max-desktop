// Generated from docs/android/privacy.md. Edit the policy Markdown file.
// dart format off
typedef PrivacySection = ({
  String title,
  List<String> paragraphs,
  Map<String, String> links,
});

const privacyRU = <PrivacySection>[
  (
    title: "Политика конфиденциальности MAXIM для Android",
    paragraphs: [
      "Редакция от 27.12.2026 для MAXIM 1.3.0-beta.3, начиная со сборки 13074. Идентификатор приложения в Google Play — one.maxim.maxim_messenger.mobile.",
      "MAXIM — неофициальный клиент мессенджера MAX. Для переписки и звонков вы входите в существующий профиль MAX. MAXIM не создаёт отдельную учётную запись. О том, как сам сервис обрабатывает данные, можно прочитать в политике конфиденциальности MAX.",
      "В этой версии нет рекламных модулей или функций продажи данных. Приложение не отправляет копию переписки, контакты или журналы действий на отдельный сервер разработчика MAXIM. Ниже описано, какие данные получают MAX, службы доставки файлов и звонков, Google и почта поддержки.",
      "По вопросам конфиденциальности и удаления данных напишите разработчику MAXIM на support@darkmsg.ru.",
    ],
    links: <String, String>{"политике конфиденциальности MAX": "https://legal.max.ru/pp", "support@darkmsg.ru": "mailto:support@darkmsg.ru"},
  ),
  (
    title: "Как попробовать MAXIM без входа",
    paragraphs: [
      "На экране входа выберите «Как пользоваться MAXIM» → «Открыть учебный профиль». Для этого не нужны номер телефона и вход в MAX. Чаты и контакты вымышлены. Тексты, которые вы вводите в учебных чатах, и временные пароли Dark Message остаются в памяти приложения. MAXIM не отправляет эти сообщения в MAX и не сохраняет их в истории вашего аккаунта. При закрытии учебного профиля приложение сбрасывает переписку и временные пароли.",
      "Если в вашей версии учебного профиля доступны вложения, голосовые сообщения и настройки, они работают только на устройстве. Изменения в учебном профиле не меняют ваш аккаунт MAX. При выходе из учебного профиля его настройки сбрасываются. Исходные файлы остаются у вас. Временные копии могут оставаться в кеше до очистки. Для примеров выбирайте файлы без личных данных.",
      "В версиях с проверкой звонка вы можете отдельно включить камеру для предпросмотра или микрофон для короткой записи и воспроизведения звука на устройстве. Приложение не сохраняет видео и не передаёт звук или изображение собеседнику. Далее описана работа с настоящим аккаунтом MAX.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Какие данные нужны для входа",
    paragraphs: [
      "Номер телефона и профиль. MAXIM предлагает телефонный код страны по региону, выбранному в настройках Android. Страну можно изменить вручную. Доступ к геолокации для этого не нужен. Если вы нажимаете «Вставить», приложение читает текст из буфера обмена.",
      "В зависимости от способа входа MAXIM передаёт в MAX номер телефона, код подтверждения, данные запроса по QR-коду, пароль для входа или токен сеанса. Токен позволяет продолжить работу без повторного ввода кода. У этой версии MAXIM нет разрешений на чтение SMS и системного журнала звонков.",
      "При изменении профиля или настроек безопасности MAXIM передаёт в MAX указанные вами данные. Это могут быть имя, фамилия, адрес электронной почты для восстановления доступа и код из письма.",
      "Соединение. Для установления и восстановления сеанса MAXIM передаёт в MAX случайный идентификатор установки, тип сеанса, язык и версию клиента из параметров подключения. При восстановлении некоторых ранее созданных сеансов в запрос также могут входить производитель и модель устройства, версия Android, архитектура процессора, разрешение экрана и часовой пояс. При сетевом подключении принимающий сервер видит IP-адрес. Приложение отслеживает доступность сети, чтобы восстанавливать соединение.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Как работают поиск и импорт контактов",
    paragraphs: [
      "Поиск в MAX доступен без доступа к телефонной книге. При вводе MAXIM ищет среди чатов и контактов, полученных из вашего аккаунта и сохранённых на устройстве. Когда вы запускаете поиск в MAX, сервис получает введённое имя или номер. В результатах видны профили, доступные вашему аккаунту. При подтверждении добавления человека MAX получает идентификатор выбранного профиля. Если вы создаёте контакт в MAX вручную, сервис получает введённые имя, фамилию и номер. Если вы разрешили MAXIM читать контакты Android, вам доступны ещё два способа поиска.",
      "Поиск на телефоне. MAXIM запрашивает у Android совпадения по имени или номеру. При выборе записи приложение подставляет номер в поле поиска. Когда вы запускаете поиск в MAX, приложение передаёт этот номер сервису.",
      "Импорт из адресной книги. После отдельного подтверждения MAXIM читает доступные записи телефонной книги, извлекает номера и исключает повторы. Чтобы найти зарегистрированные профили, за один импорт MAXIM передаёт в MAX до 50 номеров. Каждый номер отправляется отдельным запросом. Имена из телефонной книги в эти запросы не входят. MAXIM сохраняет найденные контакты на устройстве.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Переписка, файлы и звонки",
    paragraphs: [
      "Чаты. MAXIM получает из MAX список чатов, сведения об участниках и контактах, сообщения и вложения. Для доставки сообщений приложение передаёт в MAX идентификаторы чата и участников, текст, выбранные файлы и сведения о них, например имя, тип и размер. Получатели видят то, что вы отправляете в личный или групповой чат. В обычном чате при включённом индикаторе набора MAX получает сигнал о том, что вы печатаете. Этот сигнал не содержит текст черновика.",
      "Вложения и голосовые сообщения. Для выбора фото, видео и документов MAXIM открывает системное окно выбора файлов. У этой версии нет общего разрешения на чтение всей галереи. Камера нужна для съёмки, сканирования QR-кодов и видеозвонков, микрофон — для записи голосовых сообщений и разговоров. Приложение передаёт выбранные материалы через серверы MAX и его службы хранения и доставки файлов.",
      "Расшифровка речи. Если вы запрашиваете текст обычного голосового или видеосообщения, MAXIM передаёт в MAX идентификаторы записи, сообщения и чата. Приложение сохраняет полученный текст на устройстве.",
      "Звонки. Для исходящего звонка MAXIM загружает необходимые компоненты с сайта MAX и подключается к серверам, адреса которых сообщает MAX. Приложение использует идентификаторы участников, данные сеанса и параметры соединения. Собеседнику передаётся звук и, при включённой камере, видео. История исходящих вызовов сохраняется на устройстве.",
      "Уведомления. С вашего разрешения MAXIM показывает через Android уведомление о новых сообщениях. Оно не содержит имени отправителя и текста переписки.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Защита переписки",
    paragraphs: [
      "Основное соединение MAXIM с MAX использует TLS. Для отправки файлов и скачивания документов приложение проверяет, что адрес использует HTTPS и относится к разрешённым доменам служб доставки файлов. Фотографии и миниатюры MAXIM загружает только с доверенных адресов по HTTPS. Если сервер перенаправляет запрос, приложение останавливает загрузку. Обычные сообщения и вложения поступают в MAX в виде, доступном сервису для обработки.",
      "Dark Message можно включить отдельно для каждого чата. В этом режиме MAXIM шифрует новый текст и вложения на устройстве перед отправкой и отключает индикатор набора. MAX получает зашифрованное содержимое и служебные сведения для доставки, в том числе идентификаторы чата и сообщения. Ранее отправленные обычные сообщения остаются без этой защиты. Dark Message не защищает звонки.",
      "Для чтения защищённой переписки нужен пароль чата. Если вы выбрали «Запомнить на этом устройстве», прочитать переписку сможет любой, у кого есть доступ к разблокированному приложению. Кнопка «Заблокировать» в настройках Dark Message удаляет сохранённый пароль чата с устройства.",
      "Если вы сохраняете расшифрованный файл в выбранной папке или копируете текст в буфер обмена, содержимое становится доступно за пределами защищённого чата.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Сканирование и передача QR-кодов",
    paragraphs: [
      "Для распознавания QR-кодов MAXIM использует Google ML Kit. По описанию Google, библиотека распознаёт изображение на устройстве и не отправляет Google изображение или результат распознавания. Если вы подтверждаете вход другого устройства, MAXIM передаёт соответствующий запрос в MAX.",
      "Согласно сведениям Google о сборе данных, ML Kit передаёт Google по HTTPS технические сведения для диагностики и анализа работы библиотеки. Это сведения об устройстве и системе, приложении и версии библиотеки, идентификатор установки, формат и разрешение изображения, размеры входных и выходных данных, события использования, время выполнения операций и коды ошибок. Подробнее об обработке этих данных можно прочитать в политике конфиденциальности Google.",
      "Если вы делитесь QR-кодом с защищённым паролем чата Dark Message, MAXIM предоставляет выбранному приложению доступ к временной копии изображения на срок до пяти минут. Получатель может сохранить свою копию. Передавайте PIN-код по другому каналу связи.",
    ],
    links: <String, String>{"описанию Google": "https://developers.google.com/ml-kit/terms", "сведениям Google о сборе данных": "https://developers.google.com/ml-kit/android-data-disclosure", "политике конфиденциальности Google": "https://policies.google.com/privacy?hl=ru"},
  ),
  (
    title: "Где и как долго хранятся данные",
    paragraphs: [
      "На устройстве MAXIM хранит для каждого профиля отдельную базу данных с чатами, сообщениями, контактами, сведениями о вложениях, историей исходящих звонков и очередью отправки. После восстановления сети приложение может повторить отправку сообщений из очереди. Для локальной истории не задан общий срок автоматического удаления. Она может сохраняться до очистки соответствующих записей или данных приложения.",
      "В защищённом хранилище Android приложение сохраняет сведения для повторного входа, идентификатор установки и, по вашему выбору, пароли Dark Message. Защита этого хранилища не распространяется на всю локальную базу переписки. Для приложения отключено стандартное резервное копирование Android.",
      "Временные файлы могут оставаться в кеше до их удаления приложением, системой или пользователем. Файлы, которые вы отдельно сохранили или отправили в другие приложения, остаются в выбранных местах хранения.",
      "На серверах MAX и Google сроки хранения и порядок удаления определяют соответствующие сервисы. Очистка данных MAXIM на телефоне не удаляет сведения на их серверах.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Как управлять доступом и удалить данные",
    paragraphs: [
      "Изменить разрешения. Откройте настройки Android, выберите «Приложения» → MAXIM → «Разрешения». Там можно закрыть доступ к контактам, камере и микрофону. Уведомления отключаются в настройках уведомлений приложения. Отзыв разрешения ограничивает дальнейший доступ и не стирает ранее переданные данные.",
      "Очистить отдельную переписку. Откройте сведения о чате и выберите «Очистить историю». MAXIM удалит записи сообщений и вложений из локальной базы этого чата. Сообщения могут снова появиться при загрузке истории из MAX. Во вкладке «Звонки» можно отдельно очистить историю вызовов на устройстве.",
      "Выйти из профиля. В MAXIM выберите «Настройки» → «Выйти из аккаунта». При успешном выходе MAXIM всегда удаляет данные входа и сохранённые черновики текущего профиля. По умолчанию удаляются и запомненные пароли Dark Message, в том числе для чатов с временно выключенным шифрованием.",
      "Чтобы сохранить эти пароли, при выходе отметьте «Оставить пароли Dark Message на этом устройстве». Каждый раз флажок изначально снят. Пароли будут доступны после подтверждения входа в тот же аккаунт в этой копии MAXIM. Для переустановки нужна отдельная копия паролей. Если сеанс истёк или отозван, MAXIM удаляет запомненные пароли автоматически. Локальная история, контакты, параметры защиты чатов, другие профили и идентификатор установки остаются на устройстве.",
      "Удалить локальные данные всех профилей. В настройках Android откройте карточку MAXIM и выберите «Хранилище» → «Очистить хранилище» или «Удалить данные». Названия зависят от модели устройства. Очистка кеша удаляет только временные файлы. Перед полной очисткой убедитесь, что вы сможете снова войти в MAX и знаете пароли защищённых чатов. Несохранённые в другом месте данные могут быть утрачены.",
      "Удалить профиль MAX. Следуйте инструкции самого сервиса MAX. Выход из MAXIM и удаление приложения не закрывают профиль MAX. Чтобы удалить оставшиеся локальные копии, очистите данные MAXIM на каждом устройстве.",
    ],
    links: <String, String>{"Очистка кеша": "https://support.google.com/android/answer/7431795?hl=ru", "инструкции самого сервиса MAX": "https://help.max.ru/help/account/dostup_k_prophilyu/kak_udalit_svoi_prophil_v_max"},
  ),
  (
    title: "Обращения к разработчику",
    paragraphs: [
      "Если вы пишете в поддержку, разработчик MAXIM получает ваш обратный адрес, текст письма и приложенные файлы. Эти сведения нужны, чтобы разобраться в вопросе и ответить вам. Письма и вложения хранятся в почтовом ящике поддержки без фиксированного срока.",
      "Чтобы запросить доступ к своим данным у разработчика, их исправление или удаление, напишите на support@darkmsg.ru и укажите, о каких данных идёт речь. Не присылайте пароли, токены, коды входа, QR-коды доступа или личную переписку.",
    ],
    links: <String, String>{"support@darkmsg.ru": "mailto:support@darkmsg.ru"},
  ),
];
const privacyEN = <PrivacySection>[
  (
    title: "MAXIM for Android Privacy Policy",
    paragraphs: [
      "Revised on 27 December 2026 for MAXIM 1.3.0-beta.3, starting with build 13074. The Google Play application ID is one.maxim.maxim_messenger.mobile.",
      "MAXIM is an unofficial client for the MAX messaging service. To send messages and make calls, you sign in to your existing MAX account. MAXIM does not create a separate account. The MAX Privacy Policy explains how the service processes your data.",
      "This version contains no advertising modules or features for selling data. The app does not send a copy of your chats, contacts or activity logs to a separate server run by the MAXIM developer. The sections below explain what MAX, file and call services, Google and the support mailbox receive.",
      "For privacy questions and data deletion requests, email the MAXIM developer at support@darkmsg.ru.",
    ],
    links: <String, String>{"MAX Privacy Policy": "https://legal.max.ru/pp", "support@darkmsg.ru": "mailto:support@darkmsg.ru"},
  ),
  (
    title: "How to try MAXIM without signing in",
    paragraphs: [
      "On the sign-in screen, select “How to use MAXIM” → “Open practice profile”. You can try the app without a phone number or signing in to MAX. The chats and contacts are fictional. Text you enter in practice chats and temporary Dark Message passwords stay in the app’s memory. MAXIM does not send these messages to MAX or save them in your account history. When you close the practice profile, the app resets the chats and temporary passwords.",
      "In versions that support attachments, voice messages and settings in the practice profile, these functions work only on your device. Changes do not affect your MAX account. Practice settings reset when you leave the profile. Your original files stay where they are. Temporary copies may remain in the cache until it is cleared. Use sample files without personal information.",
      "In versions with a call test, you can turn on the camera for a preview or use the microphone to record and play back a short audio sample on your device. MAXIM does not save video or send audio or images to anyone during the test. The following sections describe how the app works with a live MAX account.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Data used to sign in",
    paragraphs: [
      "Phone number and profile. MAXIM suggests a country calling code based on the region selected in your Android settings. You can change the country manually. This feature does not require access to your location. When you tap “Paste”, the app reads text from the clipboard.",
      "Depending on how you sign in, MAXIM sends MAX your phone number, verification code, QR sign-in request details, sign-in password or session token. The token lets you continue using the app without entering the code again. This version of MAXIM does not have permission to read SMS messages or the system call log.",
      "When you change your profile or security settings, MAXIM sends the details you provide to MAX. These may include your first name, last name, recovery email address and the code sent to that address.",
      "Connection. To start or restore a session, MAXIM sends MAX a randomly generated installation ID, the session type, and the language and client version specified in the connection settings. When restoring certain previous sessions, the request may also include the device manufacturer and model, Android version, processor architecture, screen resolution and time zone. The receiving server can see your IP address when you connect. The app monitors network availability so it can reconnect.",
    ],
    links: <String, String>{},
  ),
  (
    title: "How contact search and import work",
    paragraphs: [
      "You can search MAX without granting access to your address book. As you type, MAXIM checks chats and contacts from your account and those stored on this device. When you run a search on MAX, the service receives the name or number you entered. Results include profiles available to your account. When you confirm adding someone, MAX receives the selected profile ID. If you create a MAX contact manually, the service receives the first name, last name and phone number you enter. If you allow MAXIM to read your Android contacts, you have two additional ways to find people.",
      "Search on your phone. MAXIM asks Android for contacts matching a name or number. When you select an entry, the app fills in the search field with that number. When you start a search on MAX, the app sends the number to the service.",
      "Import from your address book. After you confirm the import separately, MAXIM reads the available address book entries, extracts phone numbers and removes duplicates. To find registered profiles, MAXIM sends MAX up to 50 phone numbers per import. The app sends each number in a separate request. These requests do not include names from your address book. MAXIM saves the contacts it finds on your device.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Messages, files and calls",
    paragraphs: [
      "Chats. MAXIM receives your chat list, participant and contact details, messages and attachments from MAX. To deliver messages, the app sends MAX the chat and participant IDs, message text, files you select and details such as file names, types and sizes. Recipients see what you send in a private or group chat. If the typing indicator is on in a regular chat, MAX receives a signal when you type. The signal does not contain your draft text.",
      "Attachments and voice messages. MAXIM opens the system file picker so you can select photos, videos and documents. This version does not have general permission to read your entire gallery. The app uses the camera to take photos, record video, scan QR codes and make video calls. It uses the microphone for voice messages and calls. The app sends the items you select through MAX servers and the service’s file storage and delivery systems.",
      "Transcription. If you request a transcript of a regular voice or video message, MAXIM sends MAX the IDs of the recording, message and chat. The app saves the resulting transcript on your device.",
      "Calls. To make an outgoing call, MAXIM loads the required components from the MAX website and connects to servers at addresses provided by MAX. The app uses participant IDs, session details and connection settings. The other participant receives your audio and, when your camera is on, your video. Your outgoing call history is stored on your device.",
      "Notifications. With your permission, MAXIM displays an Android notification when new messages arrive. The notification does not include the sender’s name or the message text.",
    ],
    links: <String, String>{},
  ),
  (
    title: "How messages are protected",
    paragraphs: [
      "The main connection between MAXIM and MAX uses TLS. For file uploads and document downloads, the app checks that the address uses HTTPS and belongs to an allowed file delivery domain. MAXIM downloads photos and thumbnails only from trusted HTTPS addresses. If the server redirects a request, the app stops the download. MAX receives regular messages and attachments in a form the service can process.",
      "You can enable Dark Message separately for each chat. In this mode, MAXIM encrypts new text and attachments on your device before sending them and turns off the typing indicator. MAX receives encrypted content and the information needed for delivery, including the chat and message IDs. This protection does not apply to regular messages sent earlier. Dark Message does not protect calls.",
      "You need the chat password to read protected messages. If you select “Remember on this device”, anyone with access to the unlocked app can read the messages. Tapping “Lock” in the Dark Message settings removes the saved chat password from the device.",
      "If you save a decrypted file to a folder of your choice or copy text to the clipboard, the content becomes available outside the protected chat.",
    ],
    links: <String, String>{},
  ),
  (
    title: "Scanning and sharing QR codes",
    paragraphs: [
      "MAXIM uses Google ML Kit to scan QR codes. According to Google’s documentation, the library processes the image on your device and does not send Google the image or the scan result. If you approve a sign-in on another device, MAXIM sends the corresponding request to MAX.",
      "According to Google’s data disclosure, ML Kit sends technical information to Google over HTTPS for diagnostics and usage analysis. This information includes device and system details, app information, the library version, an installation ID, image format and resolution, input and output sizes, usage events, processing times and error codes. The Google Privacy Policy explains how Google processes this data.",
      "If you share a QR code containing a protected Dark Message chat password, MAXIM gives the app you select access to a temporary copy of the image for up to five minutes. The recipient can save a copy. Share the PIN through a separate channel.",
    ],
    links: <String, String>{"Google’s documentation": "https://developers.google.com/ml-kit/terms", "Google’s data disclosure": "https://developers.google.com/ml-kit/android-data-disclosure", "Google Privacy Policy": "https://policies.google.com/privacy?hl=en"},
  ),
  (
    title: "Where data is stored and for how long",
    paragraphs: [
      "On your device, MAXIM keeps a separate database for each profile. It contains chats, messages, contacts, attachment details, outgoing call history and a queue of messages awaiting delivery. When the network connection returns, the app may retry sending queued messages. There is no general automatic deletion period for local history. It may remain on the device until you clear the relevant records or the app’s data.",
      "In Android secure storage, the app saves details for signing in again, an installation ID and, if you choose, Dark Message passwords. This protection does not extend to the entire local message database. Standard Android backup is disabled for the app.",
      "Temporary files may remain in the cache until the app, the system or you remove them. Files you save separately or share with other apps remain in the locations you select.",
      "On MAX and Google servers, each service sets its own retention periods and deletion procedures. Clearing MAXIM data on your phone does not delete data from those servers.",
    ],
    links: <String, String>{},
  ),
  (
    title: "How to manage access and delete data",
    paragraphs: [
      "Change permissions. In Android settings, select “Apps” → MAXIM → “Permissions”. You can revoke access to your contacts, camera and microphone there. You can turn off notifications in the app’s notification settings. Revoking a permission limits future access and does not erase data already sent.",
      "Clear a chat. Open the chat details and select “Clear history”. MAXIM removes the message and attachment records from the local database for that chat. Messages may reappear when the app loads the chat history from MAX. You can clear the call history on your device separately in the “Calls” tab.",
      "Sign out of a profile. In MAXIM, select “Settings” → “Sign out”. When you sign out successfully, MAXIM always removes the current profile’s sign-in details and saved drafts. By default, it also removes remembered Dark Message passwords, including those for chats where encryption is paused.",
      "To keep these passwords, select “Keep Dark Message passwords on this device” when signing out. The box starts unchecked each time. You can use the passwords again after verifying your identity for the same account in this installation of MAXIM. Keep a separate copy before reinstalling the app. If your session expires or is revoked, MAXIM automatically removes remembered passwords. Local history, contacts, chat protection settings, other profiles and the installation ID remain on your device.",
      "Delete local data for all profiles. In Android settings, open the app information page for MAXIM and select “Storage” → “Clear storage” or “Clear data”. Labels vary by device. Clearing the cache removes only temporary files. Before clearing all app data, make sure you can sign back in to MAX and know the passwords for your protected chats. You may lose data you have not saved elsewhere.",
      "Delete your MAX profile. Follow the instructions from MAX. Signing out of MAXIM or uninstalling the app does not close your MAX profile. To remove any remaining local copies, clear MAXIM data on each device.",
    ],
    links: <String, String>{"Clearing the cache": "https://support.google.com/android/answer/7431795?hl=en", "the instructions from MAX": "https://help.max.ru/help/account/dostup_k_prophilyu/kak_udalit_svoi_prophil_v_max"},
  ),
  (
    title: "Contacting the developer",
    paragraphs: [
      "When you email support, the MAXIM developer receives your return email address, the text of your email and any files you attach. This information helps the developer understand your request and respond to you. Emails and attachments are stored in the support mailbox with no fixed retention period.",
      "To access, correct or delete the data the developer holds about you, email support@darkmsg.ru and specify which data your request concerns. Do not send passwords, tokens, sign-in codes, access QR codes or private conversations.",
    ],
    links: <String, String>{"support@darkmsg.ru": "mailto:support@darkmsg.ru"},
  ),
];
