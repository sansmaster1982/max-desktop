part of 'settings_screen.dart';

// Windows-only labels follow the desktop catalog and the shared language order.
String _windowsLabel(String key) {
  final row = _windowsLabels[key];
  if (row == null) return uiText(key);
  final column = languageNames.keys.toList().indexOf(uiLanguage) - 1;
  return column < 0 ? key : row[column];
}

// dart format off
const _windowsLabels = <String, List<String>>{
  "Уведомления Windows": ["Windows notifications","Notificaciones de Windows","Notificações do Windows","Notifications Windows","Windows bildirishnomalari","Апавяшчэнні Windows"],
  "Для этого профиля, пока MAXIM работает в фоне.": ["For this profile while MAXIM runs in the background.","Para este perfil mientras MAXIM se ejecuta en segundo plano.","Para este perfil enquanto o MAXIM estiver em segundo plano.","Pour ce profil quand MAXIM fonctionne en arrière-plan.","MAXIM fonda ishlaganda shu profil uchun.","Для гэтага профілю, пакуль MAXIM працуе ў фоне."],
  "Показывать текст сообщений": ["Show message text","Mostrar el texto de los mensajes","Mostrar o texto das mensagens","Afficher le texte des messages","Xabar matnini ko‘rsatish","Паказваць тэкст паведамленняў"],
  "В защищённых чатах текст всегда скрыт.": ["Text from protected chats is always hidden.","El texto de los chats protegidos siempre está oculto.","O texto dos chats protegidos fica sempre oculto.","Le texte des conversations protégées est toujours masqué.","Himoyalangan chatlardagi matn doim yashirin.","Тэкст з абароненых чатаў заўсёды схаваны."],
  "MAX пока не передал приглашение для этого профиля.": ["MAX has not supplied an invitation for this profile yet.","MAX aún no ha enviado una invitación para este perfil.","O MAX ainda não enviou um convite para este perfil.","MAX n’a pas encore fourni d’invitation pour ce profil.","MAX bu profil uchun hali taklifnoma yubormadi.","MAX пакуль не перадаў запрашэнне для гэтага профілю."],
  "Чтобы скопировать приглашение, выделите текст и нажмите Ctrl+C.": ["Select the text and press Ctrl+C to copy the invitation.","Selecciona el texto y pulsa Ctrl+C para copiar la invitación.","Selecione o texto e pressione Ctrl+C para copiar o convite.","Pour copier l’invitation, sélectionnez le texte et appuyez sur Ctrl+C.","Taklifnomani nusxalash uchun matnni tanlang va Ctrl+C tugmalarini bosing.","Каб скапіяваць запрашэнне, вылучыце тэкст і націсніце Ctrl+C."],
  "Просмотры": ["Views","Vistas","Visualizações","Vues","Ko‘rishlar","Прагляды"],
  "Реакции": ["Reactions","Reacciones","Reações","Réactions","Reaksiyalar","Рэакцыі"],
  "Архив историй": ["Story archive","Archivo de historias","Arquivo de stories","Archives des stories","Hikoyalar arxivi","Архіў гісторый"],
  "Открыть фото и видео можно в приложении MAX.": ["Open photos and videos in the MAX app.","Abre las fotos y los vídeos en la aplicación MAX.","Abra as fotos e os vídeos no app MAX.","Ouvrez les photos et les vidéos dans l’application MAX.","Rasm va videolarni MAX ilovasida oching.","Адкрыць фота і відэа можна ў праграме MAX."],
  "Не удалось загрузить архив историй.": ["Could not load the story archive.","No se pudo cargar el archivo de historias.","Não foi possível carregar o arquivo de stories.","Impossible de charger les archives des stories.","Hikoyalar arxivini yuklab bo‘lmadi.","Не ўдалося загрузіць архіў гісторый."],
  "Загрузить ещё": ["Load more","Cargar más","Carregar mais","Charger la suite","Yana yuklash","Загрузіць яшчэ"],
  "В архиве пока нет историй.": ["No stories in the archive yet.","Aún no hay historias en el archivo.","Ainda não há stories no arquivo.","Les archives ne contiennent pas encore de stories.","Arxivda hali hikoyalar yo‘q.","У архіве пакуль няма гісторый."],
  "Поиск в открытом чате": ["Find in the open chat","Buscar en el chat abierto","Pesquisar na conversa aberta","Chercher dans la discussion ouverte","Ochiq chatda qidirish","Пошук у адкрытым чаце"],
  "Ответить на последнее сообщение": ["Reply to the last message","Responder al último mensaje","Responder à última mensagem","Répondre au dernier message","Oxirgi xabarga javob berish","Адказаць на апошняе паведамленне"],
  "Открыть справку MAX": ["Open MAX Help","Abrir la ayuda de MAX","Abrir a ajuda do MAX","Ouvrir l’aide de MAX","MAX yordamini ochish","Адкрыць даведку MAX"],
  "Вернуть папку по умолчанию": ["Restore the default folder","Restaurar la carpeta predeterminada","Restaurar a pasta padrão","Rétablir le dossier par défaut","Standart jildni tiklash","Вярнуць стандартную папку"],
  "Выбранная папка недоступна. Используется системная папка.": ["The selected folder is unavailable. Using the system default.","La carpeta elegida no está disponible. Se usará la del sistema.","A pasta escolhida não está disponível. Será usada a pasta padrão do sistema.","Le dossier choisi est indisponible. Le dossier système par défaut sera utilisé.","Tanlangan jild mavjud emas. Tizim jildidan foydalaniladi.","Выбраная папка недаступная. Выкарыстоўваецца сістэмная папка."],
  "Не удалось сохранить папку загрузок.": ["Could not save the downloads folder.","No se pudo guardar la carpeta de descargas.","Não foi possível salvar a pasta de downloads.","Impossible d’enregistrer le dossier de téléchargement.","Yuklab olish jildini saqlab bo‘lmadi.","Не ўдалося захаваць папку загрузак."],
  "MAX для бизнеса": ["MAX for business","MAX para empresas","MAX para empresas","MAX pour les entreprises","Biznes uchun MAX","MAX для бізнесу"],
  "Мои истории": ["My stories","Mis historias","Meus stories","Mes stories","Hikoyalarim","Мае гісторыі"],
  "Назад": ["Back","Atrás","Voltar","Retour","Orqaga","Назад"],
  "Помощь": ["Help","Ayuda","Ajuda","Aide","Yordam","Дапамога"],
  "Пригласить друзей": ["Invite friends","Invitar amigos","Convidar amigos","Inviter des amis","Do‘stlarni taklif qilish","Запрасіць сяброў"],
  "Редактировать профиль": ["Edit profile","Editar perfil","Editar perfil","Modifier le profil","Profilni tahrirlash","Рэдагаваць профіль"],
  "Фамилия": ["Last name","Apellido","Sobrenome","Nom de famille","Familiya","Прозвішча"],
  "Данные и память": ["Data and storage","Datos y almacenamiento","Dados e armazenamento","Données et stockage","Ma’lumotlar va xotira","Даныя і памяць"],
  "Сочетания клавиш": ["Keyboard shortcuts","Atajos de teclado","Atalhos de teclado","Raccourcis clavier","Klaviatura yorliqlari","Спалучэнні клавіш"],
  "Сохранить изменения": ["Save changes","Guardar cambios","Salvar alterações","Enregistrer les modifications","O‘zgarishlarni saqlash","Захаваць змены"],
  "Посмотреть фото профиля": ["View profile photo","Ver foto de perfil","Ver foto de perfil","Voir la photo de profil","Profil rasmini ko‘rish","Паглядзець фота профілю"],
  "Открыть папку загрузок": ["Open downloads folder","Abrir carpeta de descargas","Abrir pasta de downloads","Ouvrir le dossier de téléchargement","Yuklab olish papkasini ochish","Адкрыць папку загрузак"],
  "При сохранении файла можно выбрать другую папку.": ["You can choose a different folder when saving a file.","Puedes elegir otra carpeta al guardar un archivo.","Você pode escolher outra pasta ao salvar um arquivo.","Vous pouvez choisir un autre dossier au moment d’enregistrer un fichier.","Faylni saqlashda boshqa jildni tanlashingiz mumkin.","Пры захаванні файла можна выбраць іншую папку."],
  "Не удалось открыть папку загрузок.": ["Could not open the downloads folder.","No se pudo abrir la carpeta de descargas.","Não foi possível abrir a pasta de downloads.","Impossible d’ouvrir le dossier de téléchargement.","Yuklab olish jildini ochib bo‘lmadi.","Не ўдалося адкрыць папку загрузак."],
  "Не удалось сохранить настройку.": ["Could not save the setting.","No se pudo guardar el ajuste.","Não foi possível salvar a configuração.","Impossible d’enregistrer le réglage.","Sozlamani saqlab bo‘lmadi.","Не ўдалося захаваць наладу."],
  "Нажав на Enter": ["Press Enter","Pulsar Enter","Pressionar Enter","Appuyer sur Entrée","Enter tugmasini bosish","Націснуць Enter"],
  "Нажав на Ctrl + Enter": ["Press Ctrl + Enter","Pulsar Ctrl + Enter","Pressionar Ctrl + Enter","Appuyer sur Ctrl + Entrée","Ctrl + Enter tugmalarini bosish","Націснуць Ctrl + Enter"],
  "ОТПРАВЛЯТЬ СООБЩЕНИЕ В ЧАТЕ": ["SEND CHAT MESSAGES","ENVIAR MENSAJES EN EL CHAT","ENVIAR MENSAGENS NO CHAT","ENVOYER LES MESSAGES DU CHAT","CHATDA XABAR YUBORISH","АДПРАЎЛЯЦЬ ПАВЕДАМЛЕННІ Ў ЧАЦЕ"],
  "Shift + Enter — новая строка.": ["Shift + Enter — new line.","Shift + Enter — nueva línea.","Shift + Enter — nova linha.","Maj + Entrée — nouvelle ligne.","Shift + Enter — yangi qator.","Shift + Enter — новы радок."],
  "Неофициальный клиент MAX.": ["Unofficial MAX client.","Cliente no oficial de MAX.","Cliente não oficial do MAX.","Client MAX non officiel.","Norasmiy MAX mijozi.","Неафіцыйны кліент MAX."],
  "Откройте этот раздел в официальном приложении MAX. В этой сборке он пока недоступен.": ["Open this section in the official MAX app. This build does not support it yet.","Abre esta sección en la aplicación oficial de MAX. Aún no está disponible en esta versión.","Abra esta seção no app oficial do MAX. Esta versão ainda não oferece esse recurso.","Ouvrez cette rubrique dans l’application officielle MAX. Elle n’est pas encore disponible dans cette version.","Bu bo‘limni rasmiy MAX ilovasida oching. Bu versiyada u hali mavjud emas.","Адкрыйце гэты раздзел у афіцыйнай праграме MAX. У гэтай версіі ён пакуль недаступны."],
  "Мигание значка в панели задач": ["Flash the taskbar icon","Hacer parpadear el icono de la barra de tareas","Piscar o ícone na barra de tarefas","Faire clignoter l’icône de la barre des tâches","Vazifalar panelida belgini miltillatish","Міганне значка на панэлі задач"],
  "Для новых сообщений в фоне. Без имён и текста.": ["For new messages in the background. No names or text.","Para mensajes nuevos en segundo plano. Sin nombres ni texto.","Para novas mensagens em segundo plano. Sem nomes nem texto.","Pour les nouveaux messages en arrière-plan. Sans nom ni texte.","Fonda yangi xabarlar kelganda. Ism va matn ko‘rsatilmaydi.","Для новых паведамленняў у фоне. Без імёнаў і тэксту."],
  "О себе": ["About me","Sobre mí","Sobre mim","À propos de moi","Men haqimda","Пра мяне"],
  "Загрузить фото профиля": ["Upload profile photo","Subir foto de perfil","Enviar foto de perfil","Ajouter une photo de profil","Profil rasmini yuklash","Загрузіць фота профілю"],
  "Изменить фото профиля?": ["Change profile photo?","¿Cambiar foto de perfil?","Alterar foto do perfil?","Modifier la photo de profil ?","Profil rasmi o‘zgartirilsinmi?","Змяніць фота профілю?"],
  "Изменения не подтверждены. Обновите профиль перед повтором.": ["Changes were not confirmed. Refresh your profile before retrying.","Cambios sin confirmar. Actualiza tu perfil antes de volver a intentarlo.","Alterações não confirmadas. Atualize o perfil antes de tentar novamente.","Modifications non confirmées. Actualisez votre profil avant de réessayer.","O‘zgarishlar tasdiqlanmadi. Qayta urinishdan oldin profilni yangilang.","Змены не пацверджаны. Абнавіце профіль перад паўторам."],
  "Не удалось открыть фото. Выберите JPG, PNG или WebP до 16 МиБ.": ["Could not open the photo. Select a JPG, PNG or WebP up to 16 MiB.","No se pudo abrir la foto. Elige un JPG, PNG o WebP de hasta 16 MiB.","Não foi possível abrir a foto. Escolha um JPG, PNG ou WebP de até 16 MiB.","Impossible d’ouvrir la photo. Choisissez un fichier JPG, PNG ou WebP de 16 Mio maximum.","Rasm ochilmadi. 16 MiB gacha JPG, PNG yoki WebP tanlang.","Не ўдалося адкрыць фота. Выберыце JPG, PNG або WebP да 16 МіБ."],
};
// dart format on
