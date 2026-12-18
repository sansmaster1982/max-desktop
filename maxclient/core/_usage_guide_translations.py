"""Windows usage guide. Columns follow en, es, pt-BR, fr, uz, be.

The password and recovery email headings already have shared translations.
"""

USAGE_GUIDE_TRANSLATIONS = {
    'Вход по QR-коду': (
        'Sign in with a QR code', 'Iniciar sesión con un código QR', 'Entrar com um código QR',
        'Connexion par code QR', 'QR-kod orqali kirish', 'Уваход праз QR-код'),
    'На экране входа нажмите «QR-код». На телефоне откройте MAX или MAXIM со входом по SMS. '
    'В настройках выберите «Устройства» и отсканируйте код с экрана этого компьютера. '
    'Если коды сверки различаются, отмените вход. Не пересылайте снимок QR-кода.': (
        'On the sign-in screen, click “QR code”. On your phone, open MAX or MAXIM where you signed in by SMS. '
        'In settings, select “Devices” and scan the code on this computer’s screen. '
        'If the verification codes differ, cancel sign-in. Don’t share a screenshot of the QR code.',
        'En la pantalla de inicio de sesión, haz clic en «Código QR». En el teléfono, abre MAX o MAXIM con la sesión iniciada por SMS. '
        'En los ajustes, elige «Dispositivos» y escanea el código de la pantalla de este ordenador. '
        'Si los códigos de verificación no coinciden, cancela el inicio de sesión. No compartas capturas del código QR.',
        'Na tela de login, clique em “Código QR”. No celular, abra o MAX ou o MAXIM em que você entrou por SMS. '
        'Nas configurações, selecione “Dispositivos” e escaneie o código na tela deste computador. '
        'Se os códigos de verificação forem diferentes, cancele o login. Não compartilhe capturas de tela do código QR.',
        'Sur l’écran de connexion, cliquez sur « Code QR ». Sur votre téléphone, ouvrez MAX ou MAXIM avec une session ouverte par SMS. '
        'Dans les paramètres, sélectionnez « Appareils » et scannez le code à l’écran de cet ordinateur. '
        'Si les codes de vérification diffèrent, annulez la connexion. Ne partagez pas de capture d’écran du code QR.',
        'Kirish ekranida «QR-kod»ni bosing. Telefoningizda SMS orqali kirgan MAX yoki MAXIM ilovasini oching. '
        'Sozlamalarda «Qurilmalar»ni tanlang va shu kompyuter ekranidagi kodni skanerlang. '
        'Tasdiqlash kodlari mos kelmasa, kirishni bekor qiling. QR-kodning skrinshotini hech kimga yubormang.',
        'На экране ўваходу націсніце «QR-код». На тэлефоне адкрыйце MAX або MAXIM, дзе вы ўвайшлі праз SMS. '
        'У наладах выберыце «Прылады» і адскануйце код з экрана гэтага камп’ютара. '
        'Калі коды праверкі адрозніваюцца, скасуйце ўваход. Не перасылайце здымак QR-кода.'),
    'В настройках безопасности откройте «Пароль для входа». Выберите «Включить пароль» или «Изменить пароль». '
    'Для смены понадобится текущий пароль. Если статус неизвестен, нажмите «Обновить статус пароля».': (
        'In security settings, open “Sign-in password”. Choose “Enable password” or “Change password”. '
        'You’ll need your current password to change it. If the status is unknown, click “Refresh password status”.',
        'En los ajustes de seguridad, abre «Contraseña de acceso». Elige «Activar contraseña» o «Cambiar contraseña». '
        'Para cambiarla, necesitas la contraseña actual. Si se desconoce su estado, haz clic en «Actualizar estado de la contraseña».',
        'Nas configurações de segurança, abra “Senha de acesso”. Escolha “Ativar senha” ou “Alterar senha”. '
        'Para alterá-la, você precisa da senha atual. Se o status for desconhecido, clique em “Atualizar estado da senha”.',
        'Dans les paramètres de sécurité, ouvrez « Mot de passe de connexion ». Choisissez « Activer le mot de passe » ou « Modifier le mot de passe ». '
        'Pour le modifier, vous aurez besoin du mot de passe actuel. Si son état est inconnu, cliquez sur « Actualiser l’état du mot de passe ».',
        'Xavfsizlik sozlamalarida «Kirish paroli»ni oching. «Parolni yoqish» yoki «Parolni o‘zgartirish»ni tanlang. '
        'Parolni o‘zgartirish uchun joriy parol kerak. Holat noma’lum bo‘lsa, «Parol holatini yangilash»ni bosing.',
        'У наладах бяспекі адкрыйце «Пароль для ўваходу». Выберыце «Уключыць пароль» або «Змяніць пароль». '
        'Каб змяніць пароль, спатрэбіцца цяперашні пароль. Калі стан невядомы, націсніце «Абнавіць стан пароля».'),
    'В разделе «Пароль для входа» нажмите «Изменить почту». Введите текущий пароль и адрес. '
    'Нажмите «Отправить код», введите код из письма и нажмите «Подтвердить». Проверьте адрес в настройках.': (
        'Under “Sign-in password”, click “Change email”. Enter your current password and email address. '
        'Click “Send code”, enter the code from the email and click “Confirm”. Check the address in settings.',
        'En «Contraseña de acceso», haz clic en «Cambiar correo electrónico». Introduce la contraseña actual y la dirección de correo. '
        'Haz clic en «Enviar código», introduce el código del correo y pulsa «Confirmar». Comprueba la dirección en los ajustes.',
        'Em “Senha de acesso”, clique em “Alterar e-mail”. Digite sua senha atual e o endereço de e-mail. '
        'Clique em “Enviar código”, digite o código recebido por e-mail e clique em “Confirmar”. Confira o endereço nas configurações.',
        'Sous « Mot de passe de connexion », cliquez sur « Modifier l’adresse e-mail ». Saisissez votre mot de passe actuel et l’adresse e-mail. '
        'Cliquez sur « Envoyer le code », saisissez le code reçu par e-mail puis cliquez sur « Confirmer ». Vérifiez l’adresse dans les paramètres.',
        '«Kirish paroli» bo‘limida «E-pochtani o‘zgartirish»ni bosing. Joriy parolingiz va e-pochta manzilini kiriting. '
        '«Kodni yuborish»ni bosing, xatdagi kodni kiriting va «Tasdiqlash»ni bosing. Sozlamalarda manzilni tekshiring.',
        'У раздзеле «Пароль для ўваходу» націсніце «Змяніць электронную пошту». Увядзіце цяперашні пароль і адрас пошты. '
        'Націсніце «Адправіць код», увядзіце код з ліста і націсніце «Пацвердзіць». Праверце адрас у наладах.'),
    'Кто может вам звонить': (
        'Who can call you', 'Quién puede llamarte', 'Quem pode ligar para você',
        'Qui peut vous appeler', 'Kim sizga qo‘ng‘iroq qila oladi', 'Хто можа вам тэлефанаваць'),
    'В разделе «Безопасность» выберите «Позвонить», «Пригласить в чат» или «Найти меня по номеру». '
    'Для каждого действия можно разрешить доступ всем или только контактам.': (
        'Under “Security”, select “Call”, “Invite to chat” or “Find me by phone number”. '
        'For each action, you can allow everyone or just your contacts.',
        'En «Seguridad», elige «Llamar», «Invitar al chat» o «Encontrarme por número de teléfono». '
        'Para cada acción, puedes dar acceso a todo el mundo o solo a tus contactos.',
        'Em “Segurança”, escolha “Ligar”, “Convidar para a conversa” ou “Encontrar-me pelo número de telefone”. '
        'Você pode permitir cada ação para todos ou apenas para seus contatos.',
        'Sous « Sécurité », sélectionnez « Appeler », « Inviter à la discussion » ou « Me trouver avec mon numéro ». '
        'Vous pouvez autoriser chaque action pour tout le monde ou uniquement pour vos contacts.',
        '«Xavfsizlik» bo‘limida «Qo‘ng‘iroq qilish», «Chatga taklif qilish» yoki «Meni telefon raqamim orqali topish»ni tanlang. '
        'Har bir amalni bajarishga hammaga yoki faqat kontaktlaringizga ruxsat berishingiz mumkin.',
        'У раздзеле «Бяспека» выберыце «Патэлефанаваць», «Запрасіць у чат» або «Знайсці мяне па нумары тэлефона». '
        'Кожнае дзеянне можна дазволіць усім або толькі вашым кантактам.'),
    'Шифрование чата': (
        'Chat encryption', 'Cifrado del chat', 'Criptografia da conversa',
        'Chiffrement de la discussion', 'Chatni shifrlash', 'Шыфраванне чата'),
    'Нажмите Dark Message над полем сообщения. Введите общий пароль чата дважды и нажмите «Включить». '
    'Для каждого чата выберите свой пароль. Перед закрытием чата сохраните пароль в надёжном месте.': (
        'Click Dark Message above the message box. Enter the shared chat password twice and click “Enable”. '
        'Choose a different password for each chat. Save the password somewhere safe before closing the chat.',
        'Haz clic en Dark Message encima del campo de mensaje. Introduce dos veces la contraseña compartida del chat y haz clic en «Activar». '
        'Elige una contraseña distinta para cada chat. Guárdala en un lugar seguro antes de cerrar el chat.',
        'Clique em Dark Message acima do campo de mensagem. Digite a senha compartilhada da conversa duas vezes e clique em “Ativar”. '
        'Escolha uma senha diferente para cada conversa. Guarde a senha em um local seguro antes de fechar a conversa.',
        'Cliquez sur Dark Message au-dessus du champ de saisie. Saisissez deux fois le mot de passe partagé de la discussion et cliquez sur « Activer ». '
        'Choisissez un mot de passe différent pour chaque discussion. Conservez-le en lieu sûr avant de fermer la discussion.',
        'Xabar yozish maydoni ustidagi Dark Message tugmasini bosing. Chatning umumiy parolini ikki marta kiriting va «Yoqish»ni bosing. '
        'Har bir chat uchun alohida parol tanlang. Chatni yopishdan oldin parolni xavfsiz joyga saqlang.',
        'Націсніце Dark Message над полем паведамлення. Двойчы ўвядзіце агульны пароль чата і націсніце «Уключыць». '
        'Для кожнага чата выберыце асобны пароль. Перад закрыццём чата захавайце пароль у надзейным месцы.'),
    'Как передать пароль чата': (
        'How to share a chat password', 'Cómo compartir la contraseña del chat', 'Como compartilhar a senha da conversa',
        'Comment partager le mot de passe de la discussion', 'Chat parolini qanday ulashish mumkin', 'Як перадаць пароль чата'),
    'В Dark Message нажмите «Показать QR-код». Когда собеседник отсканирует его, удерживайте кнопку «Удерживайте для PIN». '
    'Передайте шесть цифр отдельно. Этот QR-код подходит только для пароля чата.': (
        'In Dark Message, click “Show QR code”. Once the other person scans it, press and hold “Hold for PIN”. '
        'Share the six digits separately. This QR code is only for the chat password.',
        'En Dark Message, haz clic en «Mostrar código QR». Cuando la otra persona lo escanee, mantén pulsado «Mantén pulsado para ver el PIN». '
        'Comparte los seis dígitos por separado. Este código QR solo sirve para la contraseña del chat.',
        'Em Dark Message, clique em “Mostrar código QR”. Quando a outra pessoa escanear o código, pressione e segure “Segure para ver o PIN”. '
        'Compartilhe os seis dígitos separadamente. Esse código QR serve apenas para a senha da conversa.',
        'Dans Dark Message, cliquez sur « Afficher le code QR ». Une fois le code scanné par votre interlocuteur, maintenez le bouton « Maintenir pour voir le PIN » enfoncé. '
        'Communiquez les six chiffres séparément. Ce code QR sert uniquement à partager le mot de passe de la discussion.',
        'Dark Message oynasida «QR-kodni ko‘rsatish»ni bosing. Suhbatdoshingiz kodni skanerlagach, «PIN-kodni ko‘rish uchun bosib turing» tugmasini bosib turing. '
        'Olti raqamni alohida yuboring. Bu QR-kod faqat chat parolini ulashish uchun mo‘ljallangan.',
        'У Dark Message націсніце «Паказаць QR-код». Калі суразмоўца адскануе яго, націсніце і ўтрымлівайце кнопку «Утрымлівайце для PIN». '
        'Перадайце шэсць лічбаў асобна. Гэты QR-код падыходзіць толькі для пароля чата.'),
    'Фото и файлы': (
        'Photos and files', 'Fotos y archivos', 'Fotos e arquivos',
        'Photos et fichiers', 'Suratlar va fayllar', 'Фота і файлы'),
    'Нажмите скрепку и выберите один файл. Проверьте получателя и нажмите «Отправить». '
    'В обычном чате подпись можно изменить. В Dark Message файл до 64 МиБ уйдёт без подписи, текст останется в черновике.': (
        'Click the paperclip and choose one file. Check the recipient and click “Send”. '
        'In a regular chat, you can edit the caption. Dark Message sends files up to 64 MiB without a caption and keeps your text as a draft.',
        'Haz clic en el clip y elige un solo archivo. Comprueba el destinatario y pulsa «Enviar». '
        'En un chat normal, puedes editar la descripción. Dark Message envía archivos de hasta 64 MiB sin descripción y conserva el texto como borrador.',
        'Clique no clipe e escolha um arquivo. Confira o destinatário e clique em “Enviar”. '
        'Em uma conversa comum, você pode editar a legenda. O Dark Message envia arquivos de até 64 MiB sem legenda e preserva o texto como rascunho.',
        'Cliquez sur le trombone et choisissez un seul fichier. Vérifiez le destinataire et cliquez sur « Envoyer ». '
        'Dans une discussion classique, vous pouvez modifier la légende. Dark Message envoie les fichiers jusqu’à 64 Mio sans légende et conserve votre texte dans le brouillon.',
        'Qisqich belgisini bosing va bitta fayl tanlang. Qabul qiluvchini tekshiring va «Yuborish»ni bosing. '
        'Oddiy chatda izohni tahrirlashingiz mumkin. Dark Message hajmi 64 MiB gacha bo‘lgan faylni izohsiz yuboradi, matn esa qoralamada qoladi.',
        'Націсніце сашчэпку і выберыце адзін файл. Праверце атрымальніка і націсніце «Адправіць». '
        'У звычайным чаце подпіс можна змяніць. У Dark Message файл памерам да 64 МіБ будзе адпраўлены без подпісу, а тэкст застанецца ў чарнавіку.'),
    'Голосовые сообщения': (
        'Voice messages', 'Mensajes de voz', 'Mensagens de voz',
        'Messages vocaux', 'Ovozli xabarlar', 'Галасавыя паведамленні'),
    'Нажмите микрофон и говорите. Полоски показывают уровень звука. '
    'Чтобы прервать запись, нажмите паузу. Корзина удаляет запись, стрелка отправляет.': (
        'Click the microphone and start speaking. The bars show the sound level. '
        'Click the pause button to pause recording. The trash icon deletes the recording and the arrow sends it.',
        'Haz clic en el micrófono y empieza a hablar. Las barras indican el nivel de sonido. '
        'Pulsa el botón de pausa para interrumpir la grabación. La papelera la elimina y la flecha la envía.',
        'Clique no microfone e comece a falar. As barras indicam o nível do som. '
        'Clique no botão de pausa para interromper a gravação. A lixeira apaga a gravação e a seta a envia.',
        'Cliquez sur le micro et parlez. Les barres indiquent le niveau sonore. '
        'Pour interrompre l’enregistrement, cliquez sur le bouton de pause. La corbeille supprime l’enregistrement et la flèche l’envoie.',
        'Mikrofon belgisini bosing va gapiring. Chiziqlar ovoz balandligini ko‘rsatadi. '
        'Yozishni vaqtincha to‘xtatish uchun pauza tugmasini bosing. Savat belgisi yozuvni o‘chiradi, strelka esa uni yuboradi.',
        'Націсніце на мікрафон і гаварыце. Палоскі паказваюць узровень гуку. '
        'Каб прыпыніць запіс, націсніце на паўзу. Кошык выдаляе запіс, а стрэлка адпраўляе яго.'),
    'Если отправка не подтверждена': (
        'If sending is unconfirmed', 'Si no se confirma el envío', 'Se o envio não for confirmado',
        'Si l’envoi n’est pas confirmé', 'Yuborish tasdiqlanmasa', 'Калі адпраўка не пацверджана'),
    'Дождитесь подключения и проверьте историю чата. Сообщение могло дойти до собеседника. '
    'Если его нет, проверьте получателя и режим Dark Message перед повторной отправкой.': (
        'Wait for the connection and check the chat history. The other person may have received the message. '
        'If it’s missing, check the recipient and the Dark Message setting before sending it again.',
        'Espera a que se establezca la conexión y revisa el historial del chat. Es posible que la otra persona ya haya recibido el mensaje. '
        'Si el mensaje no aparece, comprueba el destinatario y el estado de Dark Message antes de volver a enviarlo.',
        'Aguarde a conexão e confira o histórico da conversa. A outra pessoa pode já ter recebido a mensagem. '
        'Se ela não aparecer no histórico, confira o destinatário e o estado do Dark Message antes de enviá-la novamente.',
        'Attendez que la connexion soit établie et consultez l’historique de la discussion. Votre interlocuteur a peut-être reçu le message. '
        'Si le message n’apparaît pas, vérifiez le destinataire et le réglage de Dark Message avant de le renvoyer.',
        'Ulanishni kuting va chat tarixini tekshiring. Xabar suhbatdoshingizga yetib borgan bo‘lishi mumkin. '
        'Xabar ko‘rinmasa, qayta yuborishdan oldin qabul qiluvchini va Dark Message rejimini tekshiring.',
        'Дачакайцеся злучэння і праверце гісторыю чата. Магчыма, суразмоўца ўжо атрымаў паведамленне. '
        'Калі яго няма ў гісторыі, праверце атрымальніка і рэжым Dark Message перад паўторнай адпраўкай.'),
    'Аудио- и видеозвонки': (
        'Voice and video calls', 'Llamadas de voz y vídeo', 'Chamadas de voz e vídeo',
        'Appels audio et vidéo', 'Ovozli va videoqo‘ng‘iroqlar', 'Аўдыя- і відэазванкі'),
    'В личном чате нажмите трубку или камеру. Если MAXIM предложит подключить звонки, нажмите «Загрузить», затем «Готово». '
    'Снова нажмите трубку или камеру и подтвердите вызов. Dark Message не шифрует звонки.': (
        'In a one-on-one chat, click the phone or camera icon. If MAXIM asks you to set up calls, click “Download”, then “Done”. '
        'Click the phone or camera again and confirm the call. Dark Message does not encrypt calls.',
        'En un chat individual, haz clic en el teléfono o la cámara. Si MAXIM te pide que actives las llamadas, pulsa «Descargar» y luego «Listo». '
        'Vuelve a pulsar el teléfono o la cámara y confirma la llamada. Dark Message no cifra las llamadas.',
        'Em uma conversa individual, clique no telefone ou na câmera. Se o MAXIM sugerir ativar as chamadas, clique em “Baixar” e depois em “Pronto”. '
        'Clique novamente no telefone ou na câmera e confirme a chamada. O Dark Message não criptografa chamadas.',
        'Dans une discussion individuelle, cliquez sur le téléphone ou la caméra. Si MAXIM vous propose d’activer les appels, cliquez sur « Télécharger » puis sur « Terminé ». '
        'Cliquez à nouveau sur le téléphone ou la caméra et confirmez l’appel. Dark Message ne chiffre pas les appels.',
        'Shaxsiy chatda telefon yoki kamera belgisini bosing. MAXIM qo‘ng‘iroqlarni yoqishni taklif qilsa, «Yuklab olish»ni, so‘ng «Tayyor»ni bosing. '
        'Telefon yoki kamera belgisini yana bosing va qo‘ng‘iroqni tasdiqlang. Dark Message qo‘ng‘iroqlarni shifrlamaydi.',
        'У асабістым чаце націсніце на слухаўку або камеру. Калі MAXIM прапануе падключыць званкі, націсніце «Спампаваць», потым «Гатова». '
        'Зноў націсніце на слухаўку або камеру і пацвердзіце выклік. Dark Message не шыфруе званкі.'),
}
